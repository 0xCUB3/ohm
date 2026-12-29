import SwiftUI

/// The panel that floats over the page while the person hides things in it:
/// what to do, or how much they hid, then Undo and Redo, and Cancel and Done.
/// It moves out of the way of what it covers.
struct BrowserElementPickerBar: View {
    // MARK: - Variables

    let picker: BrowserElementPicker
    @State private var offset = CGSize.zero
    @GestureState private var drag = CGSize.zero
    /// Where the panel is before anyone moves it: centered at the bottom.
    @State private var resting = CGRect.zero

    var body: some View {
        VStack(spacing: 12) {
            VStack(spacing: 2) {
                Group {
                    if picker.couldNotHide {
                        Text("Couldn’t hide that")
                    } else if picker.canUndo {
                        Text("\(picker.hiddenCount) items hidden")
                    } else {
                        Text("Hide Elements")
                    }
                }
                .fontWeight(.semibold)
                Group {
                    #if os(macOS)
                        Text("Click to hide. Drag to select more.")
                    #else
                        Text("Tap to hide. Hold and drag to select more.")
                    #endif
                }
                .font(.callout)
                .foregroundStyle(.secondary)
            }
            .accessibilityElement(children: .combine)
            HStack(spacing: 8) {
                Button("Undo", systemImage: "arrow.uturn.backward", action: picker.undo)
                    .labelStyle(.iconOnly).disabled(!picker.canUndo).help("Undo")
                Button("Redo", systemImage: "arrow.uturn.forward", action: picker.redo)
                    .labelStyle(.iconOnly).disabled(!picker.canRedo).help("Redo")
                Spacer(minLength: 12)
                Group {
                    Button("Cancel", action: picker.revert).help("Show everything hidden just now again")
                    Button("Done", action: picker.finish).buttonStyle(.borderedProminent)
                }
                .lineLimit(1)
                .fixedSize()
            }
            .buttonStyle(.bordered)
            .controlSize(.large)
        }
        .padding(14)
        .frame(minWidth: 300)
        .fixedSize(horizontal: true, vertical: false)
        #if os(macOS)
            .orbitFloatingSurface(in: .rect(cornerRadius: 20, style: .continuous), prominence: .popover)
        #else
            .background(.regularMaterial, in: .rect(cornerRadius: 20, style: .continuous))
            .shadow(color: .black.opacity(0.18), radius: 14, y: 4)
        #endif
        .contentShape(.rect(cornerRadius: 20))
        .onGeometryChange(for: CGRect.self) {
            $0.frame(in: .global)
        } action: {
            resting = $0
        }
        .offset(inWindow(offset, dragged: drag))
        .gesture(
            DragGesture(coordinateSpace: .global)
                .updating($drag) { value, drag, _ in drag = value.translation }
                .onEnded { offset = inWindow(offset, dragged: $0.translation) }
        )
        .padding(.bottom, 16)
        .onDisappear { if picker.isActive { picker.finish() } }
    }

    // MARK: - Actions

    /// `offset` moved by `drag`, kept where the whole panel stays in reach.
    private func inWindow(_ offset: CGSize, dragged drag: CGSize) -> CGSize {
        let side = max(0, resting.minX - 8)
        return CGSize(
            width: min(side, max(-side, offset.width + drag.width)),
            height: min(0, max(-max(0, resting.minY - 60), offset.height + drag.height)))
    }
}
