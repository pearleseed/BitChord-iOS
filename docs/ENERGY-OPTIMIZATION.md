# BitChord iOS · Kế hoạch tối ưu pin

Phạm vi là sử dụng ứng dụng, nghe nhạc khi mở màn hình và nghe nền. Đã rà mã ở 31a1231 cùng các thay đổi cục bộ hiện có. Chưa có phép đo trên iPhone thật. Các tần suất dưới đây tính theo cấu hình mặc định, tốc độ 1× và tiến trình được phép chạy. Một lượt gọi hàm không tương đương một lần đánh thức CPU, một lần truy cập mạng hay một lần ghi vật lý.

## Phần đã triển khai

- Engine chỉ tạo sampler khi đang phát. Ticker chuyển bài nghỉ khi không có bài kế hợp lệ, tắt hiệu ứng, lặp một bài hoặc tạm ngưng chuyển tiếp. Khi pause giữa fade, đồng hồ dừng cho tới khi phát lại hoặc cần hoàn tất hủy. Pha chuẩn bị và hủy vẫn có nhịp riêng.
- Định dạng đọc thành công từ file cục bộ được giữ trong DeckEntry. HLS vẫn đo động. Thông số truyền tải và tín hiệu DSP vẫn được cập nhật. Màn hình khóa dùng lại ảnh thay thế của cùng bài.
- LastPlayed bỏ qua trạng thái trùng với lần ghi thành công gần nhất trên cùng hàng đợi. Thay hoặc xóa hàng đợi sẽ xóa dấu này. Automix bỏ khâu tìm nguồn khi có phân tích đầy đủ và hợp lệ.
- Mỗi lần chờ stream có một tác vụ đợi kết quả dùng chung. Hủy bên chờ dừng theo dõi nhưng giữ tác vụ phân giải. Prefetch thuần túy không cần kiểm tra trạng thái nghe định kỳ.
- Canvas tháo đầu ra đọc pixel khi không cần lấy màu. Đồng hồ lời không thể bị sự kiện đến muộn khởi động lại sau khi rời màn hình. Các hiệu ứng chờ dừng khi scene mất trạng thái active.
- Giữ nguyên cơ chế gộp tải ảnh, kiểm tra lịch đồng bộ và sao lưu đã có. Giữ chu kỳ hiệu chỉnh màn hình khóa, lưu vị trí 5 giây và hành vi giữ sáng khi đọc lời. Việc thay đổi các hành vi này cần số đo trên máy thật.

## Đường chạy trước khi tối ưu

| Tình huống | Bằng chứng trong mã | Cách phân biệt chi phí |
|---|---|---|
| Chưa phát, đã dừng hoặc đang phát bình thường | [Khởi tạo engine](../BitChordKit/Sources/Playback/Engine/AudioPlayerEngine.swift) khởi động [ticker và sampler](../BitChordKit/Sources/Playback/Engine/AudioPlayerEngine+Configuration.swift). [Crossfade](../BitChordKit/Sources/Playback/Transitions/CrossfadeController+Phase.swift) lặp mỗi 250 ms ở idle, kể cả khi trả về sớm. Sampler thức mỗi 5 giây rồi mới kiểm tra isPlaying. | Khoảng 14.400 lượt kiểm tra idle và 720 lượt kiểm tra sampler mỗi giờ nếu chạy liên tục. Đo riêng lúc pause ở foreground. Không ngoại suy cho thời gian iOS đã đình chỉ tiến trình. |
| Phát nền ổn định | [Sampler](../BitChordKit/Sources/Playback/Engine/AudioPlayerEngine+Stop.swift) yêu cầu đọc [track, format, bitrate và access log](../BitChordKit/Sources/Playback/Audio/PlaybackStats.swift), đồng thời [xuất Now Playing](../BitChordKit/Sources/Playback/Engine/AudioPlayerEngine+System.swift) theo chu kỳ 5 giây. | Đo thời gian CPU và số lần xuất metadata trên file cục bộ so với HLS. AVFoundation có thể đã cache dữ liệu. Không mặc định mỗi lần đọc đều gây tải mạng. |
| Lưu tiến độ | [Checkpoint](../App/BitChord/Services/PlayerController+BindSettings.swift) gọi [recordPlayhead](../BitChordKit/Sources/PlaybackQueue/PlaybackQueueController+Jump.swift), báo observer và kiểm tra nâng chất lượng. [LastPlayed](../BitChordKit/Sources/PlaybackQueue/LastPlayed.swift) đã gom các cập nhật đang chờ và tách trạng thái khỏi danh sách bài. | Đếm lần ghi state và byte thực tế. [Kiểm tra nâng chất lượng](../App/BitChord/Services/QualityUpgradeController+ProofClock.swift) có điều kiện loại trừ. Đếm request riêng với số lần kiểm tra. |
| Automix | [transitionSpec](../App/BitChord/Services/AutomixTransitions.swift) có thể hỏi analyzer cho cả hai bài và lập kế hoạch theo vị trí mỗi tick. Yêu cầu đang xử lý hoặc đã phân tích có thể được bỏ qua. | So sánh lần đầu, lần có cache và khi tắt Automix trong phép thử. Tách thời gian giải mã, phân tích và tính lại kế hoạch. |
| Mở lời và video bìa | [NowPlayingScreen](../App/BitChord/Features/NowPlaying/NowPlayingScreen.swift) giữ màn hình sáng khi mở lời, kể cả pause. [LyricsPanel](../App/BitChord/Features/Lyrics/LyricsPanel.swift) và [Canvas](../App/BitChord/Features/NowPlaying/CanvasArtworkPlayer.swift) đã chặn hoạt động theo foreground. [Đồng hồ lời](../App/BitChord/Features/Lyrics/LyricFrameClock.swift) phát cập nhật theo khung hình. | Cố định độ sáng và thời gian màn hình bật để tách chi phí kết xuất. Đo thêm một lượt cho phép tự khóa. Kiểm tra số frame thực tế sau khi đóng, khóa và mở lại. Giữ hành vi đọc lời hiện tại. |
| Duyệt, tìm kiếm và trở lại ứng dụng | [Skeleton](../App/BitChord/Features/Browse/BrowseSkeletons.swift) yêu cầu cập nhật tối đa khoảng 30 Hz khi hiển thị. [scenePhaseChanged](../App/BitChord/Services/AppModel+Live.swift) kiểm tra đồng bộ thư viện, Discord và sao lưu tùy tài khoản. | Đo cuộn danh sách, mạng chậm và chuyển app liên tiếp. Tách chi phí ảnh, animation và đồng bộ khỏi chi phí phát nhạc. |
| Mở stream và chuyển bài nhanh | [waitedFor](../App/BitChord/Services/PlaybackSourceFactory+IsPinnedToYouTube.swift) kiểm tra mỗi 150 ms. Nhánh hủy giải phóng continuation nhưng watcher có thể còn chạy tới khi có kết quả hoặc phát nhạc. | Giả lập resolver chậm rồi skip và pause. Đếm watcher còn sống riêng với tác vụ tải được chủ ý giữ lại để tái sử dụng. |

## Trình tự thực hiện

Mỗi mục là một thay đổi có thể hoàn tác độc lập. Đo lại sau mỗi mục. Ưu tiên theo số liệu thực tế sau bước 0.

### 0. Lấy mốc trên thiết bị thật

- Build Release cùng cấu hình, cùng iPhone và phiên bản iOS. Giữ cố định âm lượng, đường ra âm thanh, độ sáng, chế độ nguồn, chất lượng, playlist và trạng thái cache. Để máy nguội giữa các lượt. Đo mức tụt pin khi rút sạc, tách khỏi lượt thu trace có kết nối cáp.
- Dùng Instruments Power Profiler khi thiết bị hỗ trợ, Time Profiler, File Activity, Network và SwiftUI trong các lượt riêng. Tận dụng signpost mở/đóng lời có sẵn. Đếm tổng theo phiên cho tick, sample, publish, ghi state, watcher, phân tích và frame. Không ghi log từng frame hoặc trong audio tap.
- Chạy A/B xen kẽ ít nhất ba cặp mỗi kịch bản bị ảnh hưởng. Đo 10 phút sau 2 phút làm nóng. Đo riêng khởi động và cache lạnh. Xác nhận kết quả nghe nền bằng lượt dài 60 phút. Nếu độ chênh nằm trong dao động giữa các lượt, tăng thời gian hoặc số lượt.

| Kịch bản | Thao tác | Chỉ số chính |
|---|---|---|
| A | Mở app không phát, sau đó phát rồi pause, đo hai đoạn riêng | CPU giây/phút, wakeup/s, số tick |
| B | Khóa máy, playlist offline, chuyển bài gapless | Năng lượng/phút, ghi/giờ, số lần ngắt |
| C | Lặp B với Wi-Fi và mạng di động riêng, cache lạnh và ấm | Byte/bài, request, stall, thời gian đến âm thanh đầu tiên |
| D | Cùng bài, bìa tĩnh, Canvas, lời đồng bộ, lời khi pause, lần lượt khóa/mở máy | GPU, thời gian màn hình sáng, frame trễ, sai lệch lời |
| E | Automix, crossfade thủ công và hẹn giờ ở các lượt riêng | CPU quanh điểm chuyển, sai lệch cue, khoảng lặng |
| F | Cuộn Home, tìm kiếm, mở album, đổi tab, ra/vào app 10 lần, lặp khi đang phát | Số lần cập nhật view, hitch, tải ảnh trùng, đồng bộ trùng |
| G | Mạng chậm, skip 20 lần rồi pause, thử tiếp với tai nghe Bluetooth | Watcher còn sống, request thừa, độ trễ resume |

Ghi mỗi lượt theo mẫu sau. Dùng cùng đơn vị năng lượng mà thiết bị cung cấp cho cả A và B.

| Build | Máy/iOS | Kịch bản/cache | Phút | Năng lượng/phút | CPU s/phút | Wakeup/s | Ghi MB | Mạng MB | Stall | Ghi chú |
|---|---|---|---|---|---|---|---|---|---|---|
| Chưa đo | | | | | | | | | | |

### 1. Dừng công việc không có người dùng

- Trong AudioPlayerEngine, quản lý task theo trạng thái ngay tại nơi sở hữu. Sampler chỉ sống khi thực sự phát. Hủy khi dừng và kiểm tra cancellation ngay sau sleep để tránh một lượt chạy muộn. Giữ checkpoint đồng bộ với thay đổi trạng thái.
- Chỉ cho ticker nghỉ khi idle và không có chuyển tiếp cần theo dõi. Đánh giá lại khi play, seek, đổi tốc độ, đổi bài kế tiếp, bật/tắt Automix hoặc crossfade, đổi hẹn giờ, hết buffering, gián đoạn và reset dịch vụ âm thanh. Xóa cửa sổ mix cũ khi tắt. Giữ nhịp 40/30/15 ms ở các pha đang chuyển và xử lý hủy ngay cả khi pause.
- Giữ nguyên [observer vị trí](../BitChordKit/Sources/Playback/Engine/PlaybackDeck+Invalidate.swift) vì còn kiểm tra thiếu buffer và [skip silence](../BitChordKit/Sources/Playback/Engine/AudioPlayerEngine+Items+ItemBecameCurrent.swift). Không lấy trạng thái màn hình làm điều kiện dừng audio.
- Trong waitedFor, giới hạn vòng đời watcher theo bên chờ, xử lý cả hủy trước lúc đăng ký và kết quả đến đồng thời. Giữ tác vụ resolve dùng chung. Kiểm thử trả kết quả đúng một lần.
- Đạt khi không còn tick idle hay sampler định kỳ lúc pause ổn định, không nhân đôi task sau 100 chu kỳ play/pause và không còn watcher của lượt chờ đã hủy.

### 2. Giảm chi phí khi nghe nền

- Nếu trace xác nhận chi phí, lưu thông tin định dạng ổn định theo vòng đời entry của file cục bộ. Chỉ lưu kết quả hợp lệ, thử lại khi chưa đủ thông tin. Đọc số liệu truyền tải riêng. Giữ đường đọc động cho HLS, đổi rendition và thay item.
- Tách cập nhật metadata khỏi hiệu chỉnh đồng hồ. Chỉ thử giãn hiệu chỉnh sau khi đo độ trôi. Xuất ngay khi đổi bài, seek, pause/resume, đổi tốc độ, artwork, thời lượng hoặc phiên hệ thống. Giữ chu kỳ cũ nếu màn hình khóa lệch hơn trước.
- Giữ checkpoint 5 giây phục vụ lịch sử, chất lượng và khôi phục. Nếu I/O đáng kể, bỏ ghi trùng hoàn toàn theo queue, entry, index và vị trí sau lần lưu thành công. Giữ flush khi về nền và khi kết thúc. Không tăng khoảng mất tiến độ.
- Với Automix, chỉ lưu phần bất biến của phân tích. Làm mới khi cache sẵn sàng, đổi nguồn, bài kế, cấu hình hoặc phiên bản mô hình. Vẫn tính quyết định phụ thuộc vị trí hiện tại và giữ thời gian chuẩn bị deck.

### 3. Tối ưu giao diện theo trace

- Giữ [thanh tiến độ](../App/BitChord/Features/NowPlaying/PlayerControls.swift) tách riêng. Dùng SwiftUI Instruments tìm view cha hoặc hàng bài bị cập nhật theo vị trí. Chuyển phần đọc trạng thái thường xuyên xuống view nhỏ nhất.
- Kiểm tra [đọc frame Canvas](../App/BitChord/Features/NowPlaying/CanvasArtworkPlayer+PlayerCanvasUIView.swift), listener lời và skeleton khi không hiển thị. Nếu còn chạy, dừng ở vòng đời view và đồng bộ lại ngay khi trở về. Giữ khung hình cuối để tránh chớp. Không hạ FPS toàn cục hay tự tắt Canvas.
- Nếu thấy tải trùng, chia sẻ yêu cầu ảnh cùng URL và kích thước, hủy khi không còn bên nhận. Chỉ gộp đồng bộ cùng tài khoản và cùng phạm vi. Không bỏ yêu cầu mới sau khi đổi tài khoản.

## Điều kiện hợp nhất

- Giữ nguyên nguồn, codec, bitrate, sample rate, bit depth, số kênh, EQ, DSP, lựa chọn nâng chất lượng và chính sách buffer. So sánh cùng fixture và cùng tuyến đầu ra. Kiểm tra riêng chuyển chất lượng HLS, AirPods, điều khiển màn hình khóa, cuộc gọi và phục hồi sau mất mạng.
- Theo phong cách Swift hiện có, giữ trạng thái engine trên MainActor, dùng task có chủ sở hữu và hủy rõ ràng, tận dụng clock có thể thay trong test. Không thêm singleton, polling mới, khóa hoặc cấp phát trong callback audio. Viết test hành vi trước khi sửa từng đường chạy.
- Chạy scripts/kit-test.sh --filter 'PlaybackTests|PlaybackQueueTests|PlaybackPolicyTests|AutomixTests|AudioDSPTests' và các test app liên quan qua scripts/sim-test.sh. Bổ sung ca seek sát cuối bài, pause giữa fade, lặp một bài, sleep timer, restore sau kill và đổi bài khi stats cũ đang về.
- So sánh trung vị và khoảng dao động năng lượng từng kịch bản. Chỉ giữ tối ưu khi mức giảm vượt nhiễu đo và không phát sinh stall, mất gapless, trễ lời, lỗi khôi phục hoặc tăng độ trễ điều khiển. Đo p95 khởi phát, seek và resume với ít nhất 30 thao tác mỗi loại trên mỗi build. Nếu có hồi quy, hoàn tác riêng thay đổi gây ra và chạy lại cặp đối chứng.
