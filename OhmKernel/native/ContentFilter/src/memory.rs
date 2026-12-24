//! Gives large blocks back to the system as they are freed.
//!
//! Compiling the lists takes tens of megabytes in a few large blocks. Apple's
//! allocator keeps such blocks for a later one of their size, which an app
//! that compiles its lists every few days doesn't have, so here they come
//! straight from the system and go straight back to it.
//!
//! A saved filter is read from its file's own pages, which the system drops
//! and reads again as it needs, where a copy would stay in memory for good.

use std::alloc::{GlobalAlloc, Layout, System};
use std::cell::Cell;
use std::ffi::{c_int, c_void};
use std::ptr::{copy_nonoverlapping, null_mut};

/// Blocks this large are rare, and mapping them costs next to nothing beside filling them.
const LARGE: usize = 1 << 20;
/// No block a page's alignment can't hold is mapped.
const PAGE: usize = 1 << 12;
/// The largest page of any device, which shared pages come in.
pub const SHARED_PAGE: usize = 1 << 14;

const READ_WRITE: c_int = 0x1 | 0x2;
const PRIVATE_ANONYMOUS: c_int = 0x2 | 0x1000;

unsafe extern "C" {
    fn mmap(
        address: *mut c_void,
        length: usize,
        protection: c_int,
        flags: c_int,
        file: c_int,
        offset: i64,
    ) -> *mut c_void;
    fn munmap(address: *mut c_void, length: usize) -> c_int;
    static mach_task_self_: u32;
    fn mach_vm_remap(
        target: u32,
        address: *mut u64,
        length: u64,
        mask: u64,
        flags: c_int,
        source: u32,
        source_address: u64,
        copy: c_int,
        current: *mut c_int,
        maximum: *mut c_int,
        inheritance: u32,
    ) -> c_int;
}

thread_local! {
    /// The size `sharing` waits for a block of, and the block once it comes.
    static AWAITED: Cell<(usize, *mut u8)> = const { Cell::new((usize::MAX, null_mut())) };
}

/// Runs `load`, which copies `pages` into a block of its own, and has that
/// block share the pages it copied instead. Pages that don't start on a page's
/// boundary stay copied.
pub fn sharing<T>(pages: &[u8], load: impl FnOnce() -> T) -> T {
    AWAITED.set((pages.len(), null_mut()));
    let loaded = load();
    let (_, block) = AWAITED.replace((usize::MAX, null_mut()));
    let length = pages.len() / SHARED_PAGE * SHARED_PAGE;
    // SAFETY: the block is alive, since freeing it forgets it, and as long as `pages`.
    // The system copies a shared page once either side writes to it.
    if !block.is_null()
        && pages.as_ptr().addr() % SHARED_PAGE == 0
        && unsafe { std::slice::from_raw_parts(block, length) } == &pages[..length]
    {
        const FIXED_OVERWRITE: c_int = 0x4000;
        const INHERIT_COPY: u32 = 1;
        let (mut address, mut current, mut maximum) = (block.addr() as u64, 0, 0);
        unsafe {
            mach_vm_remap(
                mach_task_self_,
                &mut address,
                length as u64,
                0,
                FIXED_OVERWRITE,
                mach_task_self_,
                pages.as_ptr().addr() as u64,
                1,
                &mut current,
                &mut maximum,
                INHERIT_COPY,
            );
        }
    }
    loaded
}

struct ReturnsLargeBlocks;

#[global_allocator]
static MEMORY: ReturnsLargeBlocks = ReturnsLargeBlocks;

fn is_mapped(size: usize, align: usize) -> bool {
    size >= LARGE && align <= PAGE
}

// A block's size and alignment, which every call names, say whether it was mapped.
unsafe impl GlobalAlloc for ReturnsLargeBlocks {
    unsafe fn alloc(&self, layout: Layout) -> *mut u8 {
        if !is_mapped(layout.size(), layout.align()) {
            return unsafe { System.alloc(layout) };
        }
        let block = unsafe { mmap(null_mut(), layout.size(), READ_WRITE, PRIVATE_ANONYMOUS, -1, 0) };
        if block as isize == -1 {
            return null_mut();
        }
        let (awaited, found) = AWAITED.get();
        // The filter leaves a few bytes to align what it copies.
        if found.is_null() && layout.size() >= awaited && layout.size() - awaited < 64 {
            AWAITED.set((awaited, block.cast()));
        }
        block.cast()
    }

    unsafe fn alloc_zeroed(&self, layout: Layout) -> *mut u8 {
        if is_mapped(layout.size(), layout.align()) {
            // The system hands out zeroed pages.
            unsafe { self.alloc(layout) }
        } else {
            unsafe { System.alloc_zeroed(layout) }
        }
    }

    unsafe fn dealloc(&self, block: *mut u8, layout: Layout) {
        if is_mapped(layout.size(), layout.align()) {
            let (awaited, found) = AWAITED.get();
            if found == block {
                AWAITED.set((awaited, null_mut()));
            }
            unsafe { munmap(block.cast(), layout.size()) };
        } else {
            unsafe { System.dealloc(block, layout) }
        }
    }

    unsafe fn realloc(&self, block: *mut u8, layout: Layout, size: usize) -> *mut u8 {
        if !is_mapped(layout.size(), layout.align()) && !is_mapped(size, layout.align()) {
            return unsafe { System.realloc(block, layout, size) };
        }
        let moved = unsafe { self.alloc(Layout::from_size_align_unchecked(size, layout.align())) };
        if !moved.is_null() {
            unsafe {
                copy_nonoverlapping(block, moved, layout.size().min(size));
                self.dealloc(block, layout);
            }
        }
        moved
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_copy_shares_the_pages_of_the_file_it_was_made_from() {
        use std::os::fd::AsRawFd;
        unsafe extern "C" {
            fn mach_vm_page_query(task: u32, address: u64, state: *mut c_int, references: *mut c_int) -> c_int;
        }
        /// Set for a page a file holds, which counts as nobody's memory.
        const FROM_FILE: c_int = 0x80;
        const LENGTH: usize = LARGE * 2;
        let path = std::env::temp_dir().join(format!("ohm-shared-pages-{}", std::process::id()));
        std::fs::write(&path, vec![7; LENGTH]).unwrap();
        let file = std::fs::File::open(&path).unwrap();
        std::fs::remove_file(&path).unwrap();
        let is_from_file = |copy: &[u8]| unsafe {
            let (mut state, mut references) = (0, 0);
            assert!(copy.iter().all(|byte| *byte == 7));
            mach_vm_page_query(
                mach_task_self_,
                copy.as_ptr().addr() as u64,
                &mut state,
                &mut references,
            );
            state & FROM_FILE != 0
        };
        unsafe {
            let mapped = mmap(null_mut(), LENGTH, 0x1, 0x2, file.as_raw_fd(), 0);
            let pages = std::slice::from_raw_parts(mapped.cast::<u8>(), LENGTH);
            assert!(!is_from_file(&pages.to_vec()));
            let copy = sharing(pages, || pages.to_vec());
            // The copy outlives what it was made from.
            munmap(mapped, LENGTH);
            assert!(is_from_file(&copy));
        }
    }

    #[test]
    fn a_block_keeps_its_bytes_across_the_large_mark() {
        let mut layout = Layout::from_size_align(LARGE / 2, 16).unwrap();
        unsafe {
            let mut block = MEMORY.alloc(layout);
            block.write_bytes(7, layout.size());
            for size in [LARGE * 3, LARGE + 1, LARGE / 4] {
                block = MEMORY.realloc(block, layout, size);
                let kept = layout.size().min(size);
                assert!((0..kept).step_by(4096).all(|at| *block.add(at) == 7));
                layout = Layout::from_size_align(size, 16).unwrap();
                block.write_bytes(7, size);
            }
            MEMORY.dealloc(block, layout);
            let zeroed = Layout::from_size_align(LARGE, 8).unwrap();
            let block = MEMORY.alloc_zeroed(zeroed);
            assert!((0..LARGE).step_by(4096).all(|at| *block.add(at) == 0));
            MEMORY.dealloc(block, zeroed);
        }
    }
}
