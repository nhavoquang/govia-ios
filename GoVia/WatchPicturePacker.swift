import Foundation

/// Packs a big map picture for the watch ("Ảnh lớn" mode) into text messages. Foundation only, so it can be compiled
/// and tested without the iOS SDK. The watch's decoder is `common/pic_decode.js`; change both together.
///
/// The watch's image view only reads LiteOS `.bin` files (it cannot open JPG or PNG), so the watch writes those itself
/// from this compact form. The picture is cut into 2x2 pieces, left to right, top to bottom, all in one byte stream.
/// Neighbouring pieces share two rows or columns, so no gap shows between them when the watch turns the map:
/// - high 4 bits: 0...12 = that many pixels of a palette colour, 13 / 14 / 15 = pixels copied from the row above,
///   straight up / one to the left / one to the right.
/// - low 4 bits: number of pixels - 1. 15 means 16 plus the following bytes; a byte of 255 says one more byte follows.
enum WatchPicturePacker {
    /// With base64 and the JSON around it a message stays under Wear Engine's limit (1028 bytes are refused).
    static let bytesPerMessage = 700

    /// - Parameter pixels: palette numbers (0...12), row by row. `width` and `height` are even.
    static func pack(_ pixels: [UInt8], width: Int, height: Int) -> [Data] {
        let w = width / 2 + 1, h = height / 2 + 1
        var messages: [Data] = []
        var current = Data()
        for piece in 0..<4 {
            let x0 = (piece % 2) * (w - 2), y0 = (piece / 2) * (h - 2)
            var part: [UInt8] = []
            part.reserveCapacity(w * h)
            for y in y0..<(y0 + h) { part += pixels[(y * width + x0)..<(y * width + x0 + w)] }
            for run in runs(part, width: w) {
                // A run is never split over two messages.
                if current.count + run.count > bytesPerMessage {
                    messages.append(current)
                    current = Data()
                }
                current.append(contentsOf: run)
            }
        }
        if !current.isEmpty { messages.append(current) }
        return messages
    }

    /// The shortest list of runs for one piece, found from the last pixel backwards.
    private static func runs(_ px: [UInt8], width w: Int) -> [[UInt8]] {
        let n = px.count
        // Pixels from here on that equal the pixel before (0), above (1), above left (2) and above right (3).
        let back = [1, w, w + 1, w - 1]
        var same = [[Int]](repeating: [Int](repeating: 0, count: n + 1), count: 4)
        var cost = [Int](repeating: 0, count: n + 1)
        var op = [UInt8](repeating: 0, count: n)
        var length = [Int](repeating: 0, count: n)
        for i in stride(from: n - 1, through: 0, by: -1) {
            // Above left of the first column would be two rows up, which the watch no longer holds.
            for k in 0..<4 where i >= back[k] && px[i] == px[i - back[k]] && !(k == 2 && i % w == 0) {
                same[k][i] = same[k][i + 1] + 1
            }
            cost[i] = Int.max
            for k in 0..<4 {
                let most = k == 0 ? 1 + same[0][i + 1] : same[k][i]
                // The longest run, or slightly less when that lets the next one start better.
                for l in stride(from: most, to: max(0, most - 4), by: -1) {
                    let c = (l < 16 ? 1 : 2 + (l - 16) / 255) + cost[i + l]
                    if c < cost[i] {
                        cost[i] = c
                        op[i] = k == 0 ? px[i] : UInt8(12 + k)
                        length[i] = l
                    }
                }
            }
        }
        var out: [[UInt8]] = []
        var i = 0
        while i < n {
            let l = length[i]
            if l < 16 {
                out.append([op[i] << 4 | UInt8(l - 1)])
            } else {
                var rest = l - 16
                var run = [op[i] << 4 | 15]
                while rest >= 255 { run.append(255); rest -= 255 }
                run.append(UInt8(rest))
                out.append(run)
            }
            i += l
        }
        return out
    }

    /// The messages for one picture: its place and colours, the numbered pieces of the stream, and the place again,
    /// because without it the pieces are useless. They may arrive in any order.
    /// - Parameter fresh: pictures sent earlier are no longer wanted.
    static func messages(id: Int, stream: [Data], palette: [Int], place: String, fresh: Bool) -> [String] {
        let colors = palette.map { String(format: "%06x", $0) }.joined()
        let head = "{\"t\":\"pic\",\"id\":\(id),\"n\":\(stream.count),\"v\":1,\(fresh ? "\"f\":1," : "")\"p\":\"\(colors)\",\(place)}"
        return [head]
            + stream.enumerated().map { "{\"t\":\"pc\",\"id\":\(id),\"i\":\($0.offset),\"d\":\"\($0.element.base64EncodedString())\"}" }
            + [head]
    }
}
