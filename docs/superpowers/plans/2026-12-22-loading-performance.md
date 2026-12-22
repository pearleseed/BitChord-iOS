# Kế hoạch tối ưu tốc độ tải BitChord iOS

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Mục tiêu** — Rút ngắn thời gian từ khi chạm bài đến khi nhạc chạy, từ khi mở trình phát đến khi thấy ảnh động, và từ khi mở Home hoặc tìm kiếm đến khi có nội dung dùng được.

**Kiến trúc** — Đo từng giai đoạn bằng đồng hồ đơn điệu. Tận dụng bộ nhớ đệm và tác vụ đang chạy trong từng dịch vụ. Ưu tiên bài đang nghe trước các lượt tải dự phòng.

**Công nghệ** — Swift, XCTest, SwiftUI, AVFoundation, URLSession. Phạm vi theo yêu cầu ngày 22/12/2026 và mã trong thư mục làm việc, gồm cả thay đổi Tidal đang làm dở. Đây là kế hoạch, chưa có số đo trên thiết bị.

## Ràng buộc chung

- Giữ chất lượng âm thanh, thứ tự nguồn, chế độ offline, chính sách mạng di động, tùy chọn Spotify và giới hạn cache clip mặc định 150 MiB.
- Không ghi URL có chữ ký, cookie, từ khóa hay tài khoản vào báo cáo. Dùng mã lượt thử và chỉ số bài trong bộ mẫu.
- Triển khai từng mục thành một thay đổi riêng sau khi có số đo. Bỏ qua giả thuyết nếu dấu vết thực thi không xác nhận. Chỉ đưa vào commit phần thay đổi thuộc mục đó.

## Các tình huống cần kiểm tra kỹ

1. Chuyển A → B → A liên tục không nhận nhầm thời gian, âm thanh hoặc ảnh của lượt trước.
2. Nguồn tải trước hết hạn hoặc bị vô hiệu hóa phải được bỏ qua.
3. Hai nơi cần cùng clip, một nơi đóng thì nơi còn lại vẫn nhận được tệp hợp lệ.
4. Album đến muộn, mất mạng hoặc chuyển sang mạng tính phí không được làm hiện sai bìa.
5. Đổi tài khoản hoặc gửi tìm kiếm khi gợi ý đang về không được hiện dữ liệu cũ.

## Cách xác định ưu tiên

Các mức dưới đây là mục tiêu đề xuất so với bản gốc, cần hiệu chỉnh sau lần đo đầu. p95 là thời gian mà 95% lượt hoàn thành trong khoảng đó. Báo cáo cả trung vị, p95, số mẫu, lỗi, số yêu cầu và dung lượng tải.

| Mức | Mốc trải nghiệm | Mục tiêu thử nghiệm |
|---|---|---|
| P0 | Chạm bài → vị trí phát đúng bài bắt đầu tăng | Giảm p95 20% khi cache trống, giữ ngưỡng tối đa 3 giây của bài kiểm thử hiện có |
| P0 | Chuyển sang bài đã tải trước → vị trí tăng | Giảm p95 15%, không tăng số lần ngắt tiếng |
| P1 | Trình phát hiện ra hoặc đổi bài khi đang mở → khung hình động đầu tiên | Giảm p95 25% trên cùng tập clip, giữ tỷ lệ tìm đúng clip |
| P2 | Mở Home → hàng đầu thao tác được, gửi tìm kiếm → kết quả đầu tiên | Giảm p95 15% cho từng luồng có vấn đề |

### 1. Đo bản gốc và tách thời gian chờ

- [ ] Mở rộng `App/BitChordUITests/PlaybackStartupUITests.swift` và `App/BitChord/Features/Browse/PlaybackStartupProbe.swift`. Thêm ca `testRapidSkipIgnoresPreviousAttempt` kiểm tra chỉ lượt cuối được kết thúc một lần. Chạy nhóm E2E bên dưới, xác nhận thiếu mã lượt thử trước khi thêm phép đo.
- [ ] Tạo `App/BitChord/Services/LoadingTrace.swift` với `mark(_ stage: Stage, attempt: UUID)` giới hạn ở bản đo. Dùng cùng mốc uptime với probe. Gắn mã ngay lúc chạm, truyền theo lượt mở, tách sự kiện hủy, lỗi và hết giờ.
- [ ] Ghi thời điểm chọn nguồn, có URL và tạo asset trong `App/BitChord/Services/PlaybackSourceFactory+StreamAssetFactory.swift`. Đối chiếu thời điểm nhận byte đầu bằng Instruments và thời điểm vị trí phát tăng bằng probe. Kiểm tra thêm trên máy thật vì vị trí phát chỉ là chỉ báo gián tiếp cho lúc nghe thấy tiếng.
- [ ] Đo Canvas riêng trên màn hình phát thật. Ghi lúc mở, cache trúng/trượt, có album, từng nguồn trả lời, có URL phát, `displayChanged(true)` trong `App/BitChord/Features/NowPlaying/CanvasArtworkPlayer+PlayerCanvasUIView.swift` và lúc màn hình khóa nhận tệp. Tách ảnh tĩnh, poster, video, trường hợp không có clip và lỗi. Không cộng các khoảng chạy song song.
- [ ] Chạy lại E2E trên simulator thử nghiệm đã đăng xuất. Probe xóa cache âm thanh nên dùng môi trường riêng. Lưu thứ tự 20 bài để phát lại cùng mẫu trước và sau, 3 vòng mỗi vòng gồm lượt đầu và lượt lặp. Kiểm tra cache thực tế vì lượt lặp vẫn có thể trượt cache. Giữ timeout trong báo cáo.
- [ ] Trên cùng iPhone, đo riêng Wi-Fi tốt, mạng chậm và mạng tính phí theo cài đặt. So sánh Canvas bật/tắt, phát từ tìm kiếm, Next và tệp đã tải. Với Canvas dùng bộ cố định có MP4, HLS, bài thiếu album và bài không có clip. Đo ít nhất 20 lượt mỗi nhóm chính. Ghi phiên bản build, máy và điều kiện mạng. Lưu kết quả đã ẩn danh cùng commit phép đo.

### 2. P0 — Giảm chờ khi phát và chuyển bài

Thư mục mã là `App/BitChord/Services/`. Đã có tải trước và chia sẻ tác vụ. `waitForSharedSource` kiểm tra trạng thái nghe mỗi 150 ms, còn kết quả nguồn có thể trả ngay. Chỉ xử lý khoảng chờ thực sự nằm trên đường phát.

- [ ] Bổ sung `testSkipWhileLookupPending` và `testExpiredOrDisabledPrefetchIsRejected` trong `App/BitChordTests/Shell/PlaybackIntegrationTests+AReadAheadJoining.swift`. Dùng nguồn giả có thể giữ và nhả phản hồi. Kiểm tra một lần resolve cho cùng yêu cầu còn hạn, không dùng nguồn đã tắt, không phát nhầm khi đổi bài.
- [ ] Chạy nhóm ứng dụng bên dưới. Dùng dấu thời gian để tái hiện một lần resolve thừa hoặc thời gian chờ sau khi bài trở thành hiện tại. Nếu cả hai đều không xảy ra, ưu tiên giai đoạn chậm nhất đã đo ở bước 1.
- [ ] Nếu resolve trùng, sửa điểm nối trong `PlaybackSourceFactory+StreamAssetFactory.swift` để dùng `lookup(for:request:atmosAllowed:)` của `PlaybackSourceFactory+ReadAheadStreams.swift` khi yêu cầu tương thích. Giữ kiểm tra hạn, quyền nguồn và thời hạn chuyển nguồn dự phòng.
- [ ] Nếu chậm do vòng kiểm tra, bổ sung tín hiệu khi item thành hiện tại cho nhánh chờ trong `PlaybackSourceFactory+IsPinnedToYouTube.swift`. Giải phóng đúng một lần khi có kết quả, đổi bài hoặc hủy. Giữ giới hạn chờ hiện có của từng chế độ. Không tăng độ sâu hàng đợi.
- [ ] Chạy lại kiểm thử ứng dụng và E2E, so sánh p95 phát trực tiếp và Next riêng. Kiểm tra cả bài tải sẵn, nguồn ghim, nâng chất lượng và mất mạng. Commit riêng thay đổi chứng minh được hiệu quả.

### 3. P1 — Tránh tải trùng video

`BitChordKit/Sources/Canvas/CanvasRepository.swift` đã gộp lượt tìm thông tin. Trong `CanvasClipCache.swift`, MP4 chưa có trên đĩa được tải toàn bộ trước khi phát. HLS có thể phát trực tiếp trong ứng dụng, còn màn hình khóa cần ghép tệp. Đo riêng hai loại.

- [ ] Trong `BitChordKit/Tests/CanvasTests/CanvasClipCacheTests.swift`, thêm `testConcurrentPlayerAndLockScreenShareMP4`. Giữ phản hồi đầu, gọi đồng thời `fetchClip` và `fetchLocalClip` với cùng URL, hủy một bên. Xác nhận chỉ một HTTP GET, bên còn lại có tệp đọc được và lần sau dùng đĩa. Chạy nhóm Canvas để xác nhận lỗi.
- [ ] Trong `BitChordKit/Sources/Canvas/CanvasClipCache.swift`, thêm bảng tác vụ theo URL đầy đủ và loại tệp trong từng cache. Dùng chung phần tải MP4, tách kết quả dự phòng URL từ xa của player với yêu cầu tệp cục bộ của màn hình khóa. Kiểm tra đĩa lần nữa trước khi tải. Xóa đúng tác vụ khi kết thúc, cho thử lại sau lỗi.
- [ ] Kiểm tra HLS với `App/BitChord/Services/CurrentTrackCanvas.swift`. Chỉ gộp các lần ghép cùng tệp. Giữ phát trực tiếp khi tệp chưa sẵn sàng. Nếu ghép HLS tranh băng thông lúc mở nhạc, thử hoãn phần ghép dự phòng tới khi nhạc chạy và đo cả độ trễ màn hình khóa.
- [ ] Chạy lại nhóm Canvas và ứng dụng, kiểm tra lỗi HTTP rồi thử lại, hai tỷ lệ khung khác nhau và giới hạn đĩa. Commit nếu giảm tải trùng và không tăng p95 phát nhạc.

### 4. P1 — Rút ngắn lúc chờ ảnh động

- [ ] Trong `App/BitChordTests/NowPlaying/CanvasFlickerTests.swift` thêm `testAlbumWaitJoinsExistingLookup`. Giả lập thiếu album và một tra cứu đã chạy từ màn hình khóa. Yêu cầu dùng chung kết quả trước khi hết khoảng chờ 700 ms, không gọi thêm nguồn. Chạy nhóm ứng dụng để tái hiện.
- [ ] Nếu khoảng chờ có ảnh hưởng, thêm `existingLookup(for:spotifyFirst:)` trả về tác vụ tương thích nếu có trong `CanvasRepository.swift`, qua `PlayerCanvasLookup` ở `App/BitChord/Features/NowPlaying/CanvasArtworkPlayer.swift`. Dùng cùng khóa và điều kiện album như `resolve`. Khi chưa có tác vụ, thử 250 ms so với 700 ms, chọn theo độ trễ, tỷ lệ khớp và số truy vấn.
- [ ] Nếu thời gian chủ yếu nằm trong `firstHit` tuần tự, thử riêng trên Wi-Fi sau khi nhạc chạy. Cho Tidal bắt đầu khi Apple còn chờ quá 300 ms, tối đa hai nguồn đồng thời. Vẫn xét Apple trước, giữ nguyên nhánh ưu tiên Spotify. Chỉ áp dụng nếu cải thiện ca Apple trả rỗng mà không vượt ngân sách dữ liệu.
- [ ] Thêm ca Apple chậm nhưng khớp, album đến muộn và Spotify bị tắt giữa chừng trong `BitChordKit/Tests/CanvasTests/CanvasRepositoryTests.swift`. Kiểm tra chuyển Wi-Fi sang mạng tính phí trong `App/BitChordTests/NowPlaying/CurrentTrackCanvasTests.swift`. Chạy lại hai nhóm, xác nhận không hiện clip cũ hoặc nháy bìa. Commit từng thử nghiệm đạt mục tiêu riêng.

### 5. P2 — Home, ảnh bìa và tìm kiếm

- [ ] Đo khởi động nguội đến hàng Home đầu tiên, thời gian ảnh bìa đầu tiên, từ gõ đến gợi ý và từ gửi đến kết quả riêng. Đối chiếu tác vụ Replay, cá nhân hóa và tạo màu nền trong `App/BitChord/Features/Browse/HomeScreen.swift` với thời gian dựng khung hình.
- [ ] Trong `App/BitChordTests/Browse/HomeFeedTests.swift` và `SearchTests.swift`, kiểm tra đổi tài khoản khi dữ liệu cũ đang về và gửi tìm kiếm khi gợi ý còn chạy. Chạy nhóm ứng dụng, ghi số yêu cầu trùng và thời điểm nội dung đầu tiên.
- [ ] Nếu có tranh chấp, trì hoãn thống kê Replay ngoài màn hình đến sau hàng đầu trong `HomeScreen.swift`. Giữ tải ảnh đang nhìn thấy, kiểm tra `App/BitChordTests/Collections/CoverPrefetchTests.swift` trước khi giảm tải ảnh ngoài màn hình.
- [ ] Nếu gợi ý còn chiếm mạng sau khi gửi, kiểm tra đường hủy tại `SearchModel+Execution.swift` và `SearchModel+Suggestions.swift` cùng thư mục Browse. Hủy công việc thừa ngay khi gửi, kiểm tra lại truy vấn và trạng thái gửi sau mỗi lần chờ. Giữ thời gian chờ khi gõ nếu chưa có bằng chứng cần đổi.
- [ ] Chạy lại nhóm ứng dụng, đo cuộn nhanh, mở lại Home, nhập tiếng Việt và tìm lại cùng từ khóa. Commit riêng từng cải tiến đạt mục tiêu.

## Lệnh kiểm tra dự kiến

Chạy từ thư mục gốc, đặt SIMULATOR_UDID thành mã simulator thử nghiệm đã đăng xuất. Ba lệnh tương ứng với nhóm ứng dụng, Canvas và E2E.

```bash
xcodebuild test -workspace BitChord.xcworkspace -scheme BitChord -testPlan BitChord -destination "platform=iOS Simulator,id=$SIMULATOR_UDID" -only-testing:BitChordTests
xcodebuild test -workspace BitChord.xcworkspace -scheme BitChord -testPlan BitChord -destination "platform=iOS Simulator,id=$SIMULATOR_UDID" -only-testing:CanvasTests
xcodebuild test -workspace BitChord.xcworkspace -scheme BitChord -testPlan BitChordE2E -destination "platform=iOS Simulator,id=$SIMULATOR_UDID" -only-testing:BitChordUITests/PlaybackStartupUITests
```

Kỳ vọng sau mỗi bước là đúng nhóm có chạy, không có ca thất bại và E2E có báo cáo cả hai lượt. Chạy lại trên máy thật với bản tối ưu hóa trước khi kết luận.

## Quyết định phát hành

So sánh từng thay đổi với cùng bản gốc. Nếu kết quả dao động lớn hơn mức cải thiện, tăng số vòng và đo lại. Loại thay đổi nếu phát sai bài, sai clip, tăng lỗi hoặc ngắt tiếng, tăng dữ liệu mạng tính phí hay làm chậm nhạc để đổi lấy hình ảnh. Ngân sách thử nghiệm trên Wi-Fi là tối đa 5% byte tăng thêm mỗi bài. Đối chiếu bộ nhớ đỉnh, CPU và năng lượng trong một phiên nghe 15 phút có chuyển bài. Giữ bảng trước/sau theo từng nhóm và hoàn tác riêng thay đổi gây hồi quy.

## Kết quả triển khai ngày 22/12/2026

Đã triển khai đánh thức tác vụ chờ khi chuyển bài, giới hạn thời gian chờ theo ngân sách còn lại, dùng chung video đang tải, nhận ngay kết quả tra cứu album đang chạy và mở video đã lưu trước khi tạo poster. Home hủy yêu cầu cũ khi đổi tài khoản. Search hủy hai tác vụ gợi ý khi gửi truy vấn.

Khi đang mở nhạc, màn hình khóa và tác vụ dự phòng nhường băng thông cho âm thanh trong tối đa khoảng 1,5 giây với HLS chưa lưu. Có thể thấy ảnh động màn hình khóa muộn hơn trong tình huống này. Trình phát vẫn được mở HLS trực tiếp. Giữ nguyên thứ tự nguồn và khoảng chờ 700 ms khi chưa có album lẫn tác vụ tra cứu để dùng chung.

### Kết quả đo phát nhạc

Xcode 27.3, simulator BitChord Startup V1, iOS 27.2, Debug, đăng xuất. Mỗi lần chạy lấy 20 kết quả tìm kiếm trực tuyến, xóa cache âm thanh rồi phát lại đúng 20 bài trong cùng tiến trình. Các lần chạy có thể khác danh sách bài, điều kiện mạng, cache ngoài âm thanh và tải máy. Thời gian tính từ lúc chạm đến lúc vị trí phát tăng. Đơn vị là giây.

| Phiên bản thử | Trung vị lần đầu | p95 lần đầu | Lâu nhất | Trong 3 giây | Trung vị phát lại | p95 phát lại |
|---|---:|---:|---:|---:|---:|---:|
| Trước thay đổi | 1,73 | 7,16 | 10,24 | 15/20 | 0,68 | 0,85 |
| Gộp tải và đánh thức khi chuyển bài | 2,38 | 6,32 | 7,96 | 14/20 | 0,72 | 1,25 |
| Thử trì hoãn video màn hình khóa cả MP4 và HLS | 1,45 | 4,71 | 5,23 | 16/20 | 0,67 | 0,87 |
| Chỉ trì hoãn HLS nền chưa lưu | 1,62 | 3,39 | 6,01 | 18/20 | 0,70 | 1,36 |

Cả bốn lượt đều trượt điều kiện mọi bài phải phát trong 3 giây ở lần đầu. Tất cả bài phát lại đều dưới 3 giây. Lượt cuối có p95 lần đầu thấp hơn nhưng p95 phát lại cao hơn bản gốc. Mẫu nhỏ và có biến động lớn, chưa thể quy chênh lệch cho riêng thay đổi mã. Lượt đo cuối chạy trước điều chỉnh cách làm mới URL hết hạn cho nguồn tải trước. Nhánh đó được kiểm tra riêng bằng nguồn giả.

### Kiểm thử có kiểm soát

Xcode báo thành công cho các nhóm được chọn. Tổng cộng 248 ca đạt, 7 ca Canvas dùng dịch vụ thật bị bỏ qua, không có lỗi kiểm thử trong nhóm này. Bài đo phát nhạc trực tuyến chạy riêng và vẫn trượt ngưỡng 3 giây.

- Hai nơi cần cùng clip MP4 chỉ tải 1 lần thay vì 2. Hai lần ghép HLS đồng thời dùng 4 yêu cầu thay vì 8, giữ nguyên nội dung tệp.
- Khi một nơi hủy, nơi đó rời ngay trong khi nơi còn lại vẫn tải được video. Tắt mạng chặn việc tham gia tra cứu đang chạy.
- Bài thử với khoảng chờ album giả lập 1 giây trả kết quả có sẵn trong dưới 0,5 giây. Đây là thời gian chọn clip. Chưa đo thời gian giải mã khung hình đầu trên iPhone.
- Kiểm tra giới hạn chờ khi mở nhạc, thông báo chuyển bài, chuyển liên tục 20 lần, hủy yêu cầu Home cũ và hủy gợi ý khi gửi tìm kiếm.

### Phạm vi còn cần xác minh

Chưa đo trên iPhone thật, mạng tính phí, mức tiêu thụ pin, bộ nhớ đỉnh, tỷ lệ khớp ảnh động và số byte mỗi bài trong phiên nghe dài. Chưa có p95 độc lập cho chuyển bài, Home, Search hoặc khung hình động đầu tiên. Giữ nguyên cấu hình chất lượng và ngưỡng kiểm thử 3 giây. Chưa áp dụng truy vấn nhiều nhà cung cấp song song hoặc dời tác vụ Replay vì chưa đo được lợi ích so với chi phí.
