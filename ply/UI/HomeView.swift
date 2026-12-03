import SwiftUI

struct HomeView: View {
    @Environment(ScanLibrary.self) private var library
    @State private var showScan = false
    @State private var showFaceScan = false
    @State private var showHeadScan = false

    var body: some View {
        NavigationStack {
            Group {
                if library.scans.isEmpty {
                    ContentUnavailableView(
                        "No Scans Yet",
                        systemImage: "cube.transparent",
                        description: Text("Tap the scan button to capture a LiDAR point cloud."))
                } else {
                    List(library.scans) { scan in
                        NavigationLink(value: scan) {
                            ScanRow(scan: scan)
                        }
                    }
                }
            }
            .navigationTitle("ply")
            .navigationDestination(for: ScanFile.self) { scan in
                ScanDetailView(scan: scan)
            }
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Menu {
                        Button {
                            showScan = true
                        } label: {
                            Label("Room / House", systemImage: "cube.transparent")
                        }
                        Button {
                            showFaceScan = true
                        } label: {
                            Label("Face", systemImage: "faceid")
                        }
                        Button {
                            showHeadScan = true
                        } label: {
                            Label("Head (photogrammetry)", systemImage: "person.crop.circle")
                        }
                    } label: {
                        Image(systemName: "plus.viewfinder")
                    }
                }
            }
        }
        .fullScreenCover(isPresented: $showScan) {
            ScanView()
        }
        .fullScreenCover(isPresented: $showFaceScan) {
            FaceScanView()
        }
        .fullScreenCover(isPresented: $showHeadScan) {
            HeadScanView()
        }
        .onAppear { library.reload() }
    }
}

private struct ScanRow: View {
    let scan: ScanFile

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(scan.name).font(.headline)
            Text("\(scan.pointCount.formatted()) \(scan.countUnit) · \(scan.fileSizeString) · \(scan.date.formatted(date: .abbreviated, time: .shortened))")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}
