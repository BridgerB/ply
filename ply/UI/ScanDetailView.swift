import SwiftUI

struct ScanDetailView: View {
    @Environment(ScanLibrary.self) private var library
    @Environment(\.dismiss) private var dismiss

    let scan: ScanFile

    @State private var showShare = false
    @State private var showRename = false
    @State private var newName = ""
    @State private var showDeleteConfirm = false
    @State private var showContinue = false
    @State private var showPreview = false

    var body: some View {
        List {
            Section("Details") {
                infoRow("Name", scan.name)
                infoRow(scan.countUnit.capitalized, scan.pointCount.formatted())
                infoRow("File size", scan.fileSizeString)
                infoRow("Created", scan.date.formatted(date: .long, time: .shortened))
                if let meta = scan.metadata {
                    if meta.kind == "head" {
                        infoRow("Type", "Head (photogrammetry, USDZ)")
                    } else if meta.kind == "face" {
                        infoRow("Type", "Face mesh (OBJ + STL, mm)")
                    } else {
                        if let kind = meta.kind, let preset = ScanPreset(rawValue: kind) {
                            infoRow("Type", preset.label)
                        }
                        infoRow("Voxel size", String(format: "%.0f mm", meta.voxelSize * 1000))
                        infoRow("Min. confidence", ConfidenceLevel(rawValue: meta.confidence)?.label ?? "—")
                    }
                }
            }
            Section {
                Button {
                    showPreview = true
                } label: {
                    Label("View in 3D", systemImage: "rotate.3d")
                }
                if scan.hasWorldMap {
                    Button {
                        showContinue = true
                    } label: {
                        Label("Continue Scanning", systemImage: "plus.viewfinder")
                    }
                }
                Button {
                    showShare = true
                } label: {
                    Label("Share / Export", systemImage: "square.and.arrow.up")
                }
                Button {
                    newName = scan.name
                    showRename = true
                } label: {
                    Label("Rename", systemImage: "pencil")
                }
                Button(role: .destructive) {
                    showDeleteConfirm = true
                } label: {
                    Label("Delete", systemImage: "trash")
                }
            }
        }
        .navigationTitle(scan.name)
        .navigationBarTitleDisplayMode(.inline)
        .fullScreenCover(isPresented: $showContinue) {
            ScanView(continueScan: scan)
        }
        .fullScreenCover(isPresented: $showPreview) {
            ZStack(alignment: .topTrailing) {
                QuickLookView(url: scan.url).ignoresSafeArea()
                Button { showPreview = false } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.title).foregroundStyle(.white, .black.opacity(0.5))
                        .padding()
                }
            }
        }
        .sheet(isPresented: $showShare) {
            ActivityView(items: shareItems)
        }
        .alert("Rename Scan", isPresented: $showRename) {
            TextField("Name", text: $newName)
            Button("Cancel", role: .cancel) {}
            Button("Save") {
                let trimmed = newName.trimmingCharacters(in: .whitespaces)
                if !trimmed.isEmpty { library.rename(scan, to: trimmed) }
                dismiss()
            }
        }
        .confirmationDialog("Delete this scan?", isPresented: $showDeleteConfirm, titleVisibility: .visible) {
            Button("Delete", role: .destructive) {
                library.delete(scan)
                dismiss()
            }
            Button("Cancel", role: .cancel) {}
        }
    }

    /// For a face mesh, share both the STL and the OBJ; otherwise just the file.
    private var shareItems: [Any] {
        guard scan.isMesh else { return [scan.url] }
        let objURL = scan.url.deletingPathExtension().appendingPathExtension("obj")
        return FileManager.default.fileExists(atPath: objURL.path) ? [scan.url, objURL] : [scan.url]
    }

    private func infoRow(_ label: String, _ value: String) -> some View {
        HStack {
            Text(label).foregroundStyle(.secondary)
            Spacer()
            Text(value)
        }
    }
}
