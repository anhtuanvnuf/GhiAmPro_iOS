import SwiftUI

struct ContentView: View {
    @StateObject private var manager = AudioRecorderManager()
    @Environment(\.scenePhase) private var scenePhase

    @State private var searchText = ""
    @State private var onlyFavorites = false
    @State private var editingItem: RecordingItem? = nil
    @State private var editTitle = ""
    @State private var editNote = ""
    @State private var transcriptItem: RecordingItem? = nil
    @State private var showSettings = false

    private var filteredRecordings: [RecordingItem] {
        manager.recordings.filter { item in
            if onlyFavorites && !item.isFavorite { return false }
            if !searchText.isEmpty {
                let q = searchText.lowercased()
                return item.title.lowercased().contains(q)
                    || item.note.lowercased().contains(q)
                    || item.transcript.lowercased().contains(q)
            }
            return true
        }
    }

    var body: some View {
        NavigationStack {
            ZStack(alignment: .bottom) {
                Color.black.ignoresSafeArea()

                VStack(spacing: 0) {
                    // Permission denied banner with 1-tap redirect to iOS Settings
                    if manager.micPermission == .denied {
                        VStack(alignment: .leading, spacing: 10) {
                            Label("Chưa cấp quyền Micro cho Ghi Âm Pro", systemImage: "mic.slash.fill")
                                .font(.headline)
                                .foregroundColor(.orange)
                            Text("Ứng dụng chỉ cần bạn bật quyền Micro 1 lần trong Cài đặt iPhone để luôn tự động ghi âm.")
                                .font(.caption)
                                .foregroundColor(.gray)
                            Button {
                                manager.openAppPermissionSettings()
                            } label: {
                                Text("Mở Cài đặt cấp quyền ngay")
                                    .font(.subheadline.bold())
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 10)
                                    .background(Color.red)
                                    .foregroundColor(.white)
                                    .cornerRadius(12)
                            }
                        }
                        .padding()
                        .background(Color(white: 0.1))
                        .cornerRadius(16)
                        .padding(.horizontal)
                        .padding(.top, 8)
                    }

                    if let banner = manager.statusBanner {
                        HStack {
                            Text(banner).font(.caption).foregroundColor(.orange)
                            Spacer()
                            Button("Đóng") { manager.statusBanner = nil }.font(.caption.bold())
                        }
                        .padding(10)
                        .background(Color.orange.opacity(0.15))
                        .cornerRadius(12)
                        .padding(.horizontal)
                        .padding(.top, 6)
                    }

                    // Filter Pills: Tất cả / Yêu thích
                    HStack(spacing: 8) {
                        filterChip(title: "Tất cả", active: !onlyFavorites) { onlyFavorites = false }
                        filterChip(title: "★ Yêu thích", active: onlyFavorites) { onlyFavorites = true }
                        Spacer()
                    }
                    .padding(.horizontal)
                    .padding(.vertical, 8)

                    if filteredRecordings.isEmpty {
                        Spacer()
                        VStack(spacing: 10) {
                            Image(systemName: "waveform")
                                .font(.system(size: 42))
                                .foregroundColor(.gray)
                            Text("Chưa có bản ghi âm nào")
                                .font(.headline)
                            Text("Ứng dụng luôn lắng nghe và tự động ghi âm khi phát hiện giọng nói, hoặc nhấn nút đỏ bên dưới.")
                                .font(.caption)
                                .foregroundColor(.gray)
                                .multilineTextAlignment(.center)
                                .padding(.horizontal, 36)
                        }
                        Spacer()
                    } else {
                        List {
                            ForEach(filteredRecordings) { item in
                                recordingRow(item)
                                    .listRowBackground(Color(white: 0.08))
                            }
                            .onDelete { offsets in
                                for idx in offsets {
                                    manager.deleteItem(filteredRecordings[idx])
                                }
                            }
                        }
                        .listStyle(.insetGrouped)
                        .scrollContentBackground(.hidden)
                        .padding(.bottom, 140)
                    }
                }

                // Bottom Recorder Dock
                recorderDock
            }
            .navigationTitle("Ghi Âm Pro")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $searchText, prompt: "Tìm theo tên hoặc văn bản...")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { showSettings = true } label: {
                        Image(systemName: "gearshape.fill").foregroundColor(.white)
                    }
                }
            }
            .onAppear {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                    manager.initializeOnAppear()
                }
            }
            .onChange(of: scenePhase) { newPhase in
                if newPhase == .active {
                    manager.refreshPermissionOnForeground()
                }
            }
            .sheet(item: $editingItem) { item in
                editSheet(item)
            }
            .sheet(item: $transcriptItem) { item in
                transcriptSheet(item)
            }
            .sheet(isPresented: $showSettings) {
                settingsSheet
            }
        }
    }

    private func filterChip(title: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.caption.bold())
                .padding(.horizontal, 14)
                .padding(.vertical, 7)
                .background(active ? Color.white : Color(white: 0.14))
                .foregroundColor(active ? .black : .white)
                .clipShape(Capsule())
        }
    }

    private func recordingRow(_ item: RecordingItem) -> some View {
        let isPlaying = manager.playingId == item.id
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                Button {
                    manager.togglePlay(item)
                } label: {
                    Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 16, weight: .bold))
                        .frame(width: 40, height: 40)
                        .background(isPlaying ? Color.red : Color(white: 0.18))
                        .foregroundColor(.white)
                        .clipShape(Circle())
                }
                .buttonStyle(.plain)

                VStack(alignment: .leading, spacing: 3) {
                    Text(item.title)
                        .font(.subheadline.bold())
                        .foregroundColor(.white)
                        .lineLimit(1)
                    HStack(spacing: 6) {
                        Text(item.createdAt, style: .date)
                        Text("·")
                        Text(formatTime(item.duration)).monospacedDigit()
                        Text("·")
                        Text(item.fileSizeText)
                    }
                    .font(.caption2)
                    .foregroundColor(.gray)
                }

                Spacer()

                Button { manager.toggleFavorite(item) } label: {
                    Image(systemName: item.isFavorite ? "star.fill" : "star")
                        .foregroundColor(item.isFavorite ? .yellow : .gray)
                }
                .buttonStyle(.plain)
            }

            if isPlaying {
                HStack(spacing: 8) {
                    Text(formatTime(manager.playbackTime))
                        .font(.caption2.monospacedDigit())
                        .foregroundColor(.gray)
                    Slider(
                        value: Binding(
                            get: { manager.playbackTime },
                            set: { manager.seekPlayback(to: $0) }
                        ),
                        in: 0...max(0.5, manager.playbackDuration)
                    )
                    .tint(.red)
                    Button("\(String(format: "%.2gx", manager.playbackRate))") {
                        manager.cyclePlaybackRate()
                    }
                    .font(.caption2.bold())
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .background(Color(white: 0.2))
                    .cornerRadius(6)
                }
            }

            HStack(spacing: 10) {
                Button {
                    transcriptItem = item
                    if item.transcript.isEmpty {
                        manager.transcribeRecording(item)
                    }
                } label: {
                    Label(manager.transcribingId == item.id ? "Đang chuyển..." : "Văn bản", systemImage: "text.quote")
                        .font(.caption.bold())
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(Color.indigo.opacity(0.25))
                        .foregroundColor(.indigo)
                        .cornerRadius(8)
                }
                .buttonStyle(.plain)

                Button {
                    editTitle = item.title
                    editNote = item.note
                    editingItem = item
                } label: {
                    Text("Sửa")
                        .font(.caption.bold())
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(Color(white: 0.18))
                        .foregroundColor(.white)
                        .cornerRadius(8)
                }
                .buttonStyle(.plain)

                ShareLink(item: item.fileURL) {
                    Text("Xuất")
                        .font(.caption.bold())
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(Color.blue.opacity(0.25))
                        .foregroundColor(.blue)
                        .cornerRadius(8)
                }
                .buttonStyle(.plain)

                Spacer()
            }

            if !item.transcript.isEmpty {
                Text(item.transcript)
                    .font(.caption)
                    .foregroundColor(.gray)
                    .lineLimit(2)
            }
        }
        .padding(.vertical, 4)
    }

    private var recorderDock: some View {
        VStack(spacing: 12) {
            // Live auto-listen dB meter
            VStack(spacing: 6) {
                HStack {
                    Circle()
                        .fill(manager.isRecording ? Color.red : (manager.isAutoListening ? Color.green : Color.orange))
                        .frame(width: 8, height: 8)
                    Text(manager.isRecording
                         ? (manager.isPaused ? "Đã tạm dừng" : "Đang ghi âm · \(formatTime(manager.elapsedSeconds))")
                         : (manager.isAutoListening ? "Đang lắng nghe · Tự ghi khi có giọng nói" : "Chờ cấp quyền Micro"))
                        .font(.caption.bold())
                        .foregroundColor(.white)
                    Spacer()
                    Text("\(Int(manager.currentDb)) dB")
                        .font(.caption2.monospacedDigit())
                        .foregroundColor(.gray)
                }

                GeometryReader { geo in
                    let pct = CGFloat(max(0.03, min(1.0, (manager.currentDb + 60) / 60)))
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color(white: 0.18))
                        Capsule()
                            .fill(manager.currentDb >= manager.voxThresholdDb ? Color.red : Color.green)
                            .frame(width: geo.size.width * pct)
                    }
                }
                .frame(height: 6)
            }
            .padding(10)
            .background(Color(white: 0.1))
            .cornerRadius(14)

            HStack {
                if manager.isRecording {
                    Button("Hủy") { manager.cancelRecording() }
                        .font(.subheadline.bold())
                        .foregroundColor(.gray)
                        .frame(width: 80, alignment: .leading)
                } else {
                    Text("M4A · iOS")
                        .font(.caption2)
                        .foregroundColor(.gray)
                        .frame(width: 80, alignment: .leading)
                }

                Spacer()

                Button {
                    if manager.isRecording {
                        manager.stopAndSaveRecording()
                    } else {
                        manager.startRecording(autoTriggered: false)
                    }
                } label: {
                    ZStack {
                        Circle()
                            .stroke(Color.gray.opacity(0.6), lineWidth: 4)
                            .frame(width: 68, height: 68)
                        if manager.isRecording {
                            RoundedRectangle(cornerRadius: 8)
                                .fill(Color.red)
                                .frame(width: 28, height: 28)
                        } else {
                            Circle()
                                .fill(Color.red)
                                .frame(width: 54, height: 54)
                        }
                    }
                }

                Spacer()

                if manager.isRecording {
                    Button(manager.isPaused ? "Tiếp tục" : "Tạm dừng") {
                        manager.togglePause()
                    }
                    .font(.subheadline.bold())
                    .foregroundColor(.white)
                    .frame(width: 80, alignment: .trailing)
                } else {
                    Spacer().frame(width: 80)
                }
            }
        }
        .padding(.horizontal)
        .padding(.top, 12)
        .padding(.bottom, 16)
        .background(.ultraThinMaterial)
    }

    private func editSheet(_ item: RecordingItem) -> some View {
        NavigationStack {
            Form {
                Section("Thông tin bản ghi") {
                    TextField("Tên bản ghi", text: $editTitle)
                    TextField("Mô tả ngắn", text: $editNote)
                }
            }
            .navigationTitle("Chỉnh sửa")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Hủy") { editingItem = nil }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Lưu") {
                        manager.updateItem(id: item.id, title: editTitle, note: editNote)
                        editingItem = nil
                    }
                }
            }
        }
    }

    private func transcriptSheet(_ item: RecordingItem) -> some View {
        let current = manager.recordings.first(where: { $0.id == item.id }) ?? item
        return NavigationStack {
            VStack(spacing: 12) {
                if manager.transcribingId == item.id {
                    ProgressView("Đang chuyển âm thanh sang văn bản Tiếng Việt...")
                        .padding()
                }
                TextEditor(text: Binding(
                    get: { current.transcript },
                    set: { manager.updateTranscript(for: item.id, text: $0) }
                ))
                .padding(8)
                .background(Color(white: 0.12))
                .cornerRadius(12)

                HStack {
                    Button("Chuyển lại bằng Apple AI") {
                        manager.transcribeRecording(current)
                    }
                    .buttonStyle(.borderedProminent)
                    Spacer()
                    Button("Sao chép") {
                        UIPasteboard.general.string = current.transcript
                    }
                    .buttonStyle(.bordered)
                }
            }
            .padding()
            .navigationTitle("Văn bản lời")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Xong") { transcriptItem = nil }
                }
            }
        }
    }

    private var settingsSheet: some View {
        NavigationStack {
            Form {
                Section("Tự động ghi theo giọng nói") {
                    VStack(alignment: .leading) {
                        Text("Ngưỡng kích hoạt: \(Int(manager.voxThresholdDb)) dB")
                        Slider(value: $manager.voxThresholdDb, in: -50...(-15), step: 1)
                    }
                    Picker("Tự lưu sau khi im lặng", selection: $manager.voxSilenceTimeout) {
                        Text("3 giây").tag(TimeInterval(3))
                        Text("5 giây").tag(TimeInterval(5))
                        Text("8 giây").tag(TimeInterval(8))
                        Text("15 giây").tag(TimeInterval(15))
                    }
                }
                Section("Quyền hệ thống") {
                    Button("Mở Cài đặt quyền iPhone (Micro & Giọng nói)") {
                        manager.openAppPermissionSettings()
                    }
                }
            }
            .navigationTitle("Cài đặt")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Xong") { showSettings = false }
                }
            }
        }
    }

    private func formatTime(_ sec: TimeInterval) -> String {
        let s = max(0, Int(sec))
        return String(format: "%02d:%02d", s / 60, s % 60)
    }
}
