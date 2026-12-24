//! Gives large blocks back to the system as they are freed.
//!
//! Compiling the lists takes tens of megabytes in a few large blocks. Apple's
//! allocator keeps such blocks for a later one of their size, which an app
//! that compiles its lists every few days doesn't have, so here they come
//! straight from the system and go straight back to it.

use std::alloc::{GlobalAlloc, Layout, System};
use std::ffi::{c_int, c_void};
use std::ptr::{copy_nonoverlapping, null_mut};

/// Blocks this large are rare, and mapping them costs next to nothing beside filling them.
const LARGE: usize = 1 << 20;
/// No block a page's alignment can't hold is mapped.
const PAGE: usize = 1 << 12;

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
        let block = unsafe {
            mmap(
                null_mut(),
                layout.size(),
                READ_WRITE,
                PRIVATE_ANONYMOUS,
                -1,
                0,
            )
        };
        if block as isize == -1 {
            null_mut()
        } else {
            block.cast()
        }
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
