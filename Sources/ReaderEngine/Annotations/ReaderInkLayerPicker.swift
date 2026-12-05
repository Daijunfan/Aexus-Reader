import SwiftUI
import MarginCore

@MainActor
struct ReaderInkLayerPicker: View {
    @ObservedObject var store: MarginWorkspaceStore
    let documentID: String
    var iconOnly = false

    @State private var isPresented = false
    @State private var name = ""
    @State private var editingLayer: ReaderInkLayer?
    @State private var layerToDelete: ReaderInkLayer?

    private var state: ReaderInkLayerState { store.readerInkLayers(for: documentID) }

    var body: some View {
        Button {
            name = ""
            editingLayer = nil
            isPresented.toggle()
        } label: {
            if iconOnly {
                Image(systemName: "square.3.layers.3d")
            } else {
                Label(state.activeLayer.title, systemImage: "square.3.layers.3d")
                    .lineLimit(1)
            }
        }
        .controlSize(.small)
        .accessibilityLabel("手写图层")
        .accessibilityValue(state.activeLayer.title)
        .accessibilityIdentifier("reader.inkLayers")
        .help("切换或叠加手写层")
        .popover(isPresented: $isPresented, arrowEdge: .bottom) { panel }
        .onChange(of: documentID) { _, _ in isPresented = false }
    }

    private var panel: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("手写图层").font(.headline)
            ScrollView {
                VStack(spacing: 4) {
                    ForEach(state.layers) { layer in
                        HStack {
                            Button {
                                edit(.select(layer.id))
                            } label: {
                                HStack {
                                    Image(systemName: layer.id == state.activeID ? "checkmark.circle.fill" : "circle")
                                        .foregroundStyle(layer.id == state.activeID ? Color.accentColor : .secondary)
                                    Text(layer.title).lineLimit(1)
                                    Spacer(minLength: 0)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityAddTraits(layer.id == state.activeID ? .isSelected : [])
                            .accessibilityIdentifier("reader.inkLayers.select.\(layer.id)")
                            if layer.id != ReaderInkLayer.base.id {
                                Menu {
                                    Button("重命名或合并…") {
                                        editingLayer = layer
                                        name = layer.title
                                    }
                                    Button("删除图层…", role: .destructive) { layerToDelete = layer }
                                } label: {
                                    Image(systemName: "ellipsis.circle")
                                }
                                .menuStyle(.borderlessButton)
                                .fixedSize()
                                .accessibilityLabel("\(layer.title) 操作")
                            }
                        }
                        .padding(.vertical, 3)
                    }
                }
            }
            .frame(idealHeight: min(168, CGFloat(state.layers.count) * 26 + 4), maxHeight: 168)
            HStack {
                TextField(editingLayer == nil ? "新建或切换图层" : "输入新图层名称", text: $name)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(saveName)
                    .accessibilityIdentifier("reader.inkLayers.name")
                if editingLayer != nil {
                    Button("取消") { resetName() }
                }
                Button(editingLayer == nil ? "确定" : "应用", action: saveName)
                    .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .accessibilityIdentifier("reader.inkLayers.apply")
            }
            if editingLayer != nil {
                Text("输入已有图层的名称可合并笔迹")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Divider()
            Picker("参考叠加层", selection: Binding(
                get: { state.referenceID }, set: { edit(.overlay($0)) }
            )) {
                Text("无").tag(nil as String?)
                ForEach(state.layers.filter { $0.id != state.activeID }) { layer in
                    Text(layer.title).tag(Optional(layer.id))
                }
            }
            .accessibilityIdentifier("reader.inkLayers.overlay")
            Toggle("将新文本框绑定到当前手写层", isOn: Binding(
                get: { state.bindsTextboxes }, set: { edit(.bindTextboxes($0)) }
            ))
        }
        .padding(12)
        .frame(width: 300)
        .controlSize(.small)
        .alert("删除手写层？", isPresented: Binding(
            get: { layerToDelete != nil }, set: { if !$0 { layerToDelete = nil } }
        ), presenting: layerToDelete) { layer in
            Button("删除", role: .destructive) {
                if editingLayer?.id == layer.id { resetName() }
                edit(.delete(layer.id))
            }
            Button("取消", role: .cancel) {}
        } message: { layer in
            Text("「\(layer.title)」的笔迹和绑定的文本框将随图层删除。")
        }
    }

    private func saveName() {
        guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        if let editingLayer {
            edit(.renameOrMerge(id: editingLayer.id, title: name))
        } else {
            edit(.createOrSelect(name))
        }
        resetName()
    }

    private func resetName() {
        editingLayer = nil
        name = ""
    }

    private func edit(_ operation: ReaderInkLayerState.Edit) {
        store.editReaderInkLayers(operation, documentID: documentID)
    }
}
