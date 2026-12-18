@preconcurrency import AVFoundation
import BitChordCore
import Foundation

/// An `AVAssetResourceLoadingRequest` handed across tasks. Every call on it is made on the
/// loader's serial queue, in the order the serving task issued them.
final class LoadingRequest: Sendable {
    private let requestBox: UncheckedSendableBox<AVAssetResourceLoadingRequest>
    var request: AVAssetResourceLoadingRequest { requestBox.value }
    let queue: DispatchQueue

    init(_ request: AVAssetResourceLoadingRequest, queue: DispatchQueue) {
        self.requestBox = UncheckedSendableBox(request)
        self.queue = queue
    }

    /// The byte range the data request wants, clamped to the resource; nil without a data request.
    func dataRange(length: Int64) -> Range<Int64>? {
        guard let dataRequest = request.dataRequest else { return nil }
        let start = max(0, dataRequest.requestedOffset)
        let end =
            dataRequest.requestsAllDataToEndOfResource
            ? length
            : min(length, start + Int64(dataRequest.requestedLength))
        return start < end ? start..<end : nil
    }

    func answer(_ info: AudioContentInfo, entireLengthAvailable: Bool) {
        queue.async { [request] in
            guard let content = request.contentInformationRequest else { return }
            content.contentType = info.contentType ?? AudioContentType.mpeg4Audio
            content.contentLength = info.contentLength
            content.isByteRangeAccessSupported = true
            content.isEntireLengthAvailableOnDemand = entireLengthAvailable
        }
    }

    func respond(with data: Data) {
        queue.async { [request] in
            guard !request.isCancelled, !request.isFinished else { return }
            request.dataRequest?.respond(with: data)
        }
    }

    func finish() {
        queue.async { [request] in
            guard !request.isCancelled, !request.isFinished else { return }
            request.finishLoading()
        }
    }

    func finish(with error: Error) {
        queue.async { [request] in
            guard !request.isCancelled, !request.isFinished else { return }
            request.finishLoading(with: error)
        }
    }
}
