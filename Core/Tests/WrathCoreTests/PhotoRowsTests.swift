import Testing

@testable import WrathCore

@Suite struct PhotoRowsTests {
    private let phone = 366.0

    @Test func aLargeFirstPhotoIsUsedWhenTheOthersStillFillTheirRows() {
        #expect(PhotoRows.arrange(Array(repeating: 0.8, count: 7), width: phone) == [0..<1, 1..<3, 3..<5, 5..<7])
        #expect(PhotoRows.arrange(Array(repeating: 0.8, count: 6), width: phone) == [0..<2, 2..<4, 4..<6])
        #expect(PhotoRows.arrange(Array(repeating: 0.8, count: 2), width: phone) == [0..<2])
    }

    @Test func widePhotosGetTheirOwnRowAndTallOnesShare() {
        #expect(PhotoRows.arrange([1.78, 1.5, 1.78], width: phone) == [0..<1, 1..<2, 2..<3])
        #expect(PhotoRows.arrange([0.5625, 0.5625, 0.5625], width: phone) == [0..<3])
    }

    @Test func aWideScreenHasNoOversizedPhoto() {
        let rows = PhotoRows.arrange(Array(repeating: 0.8, count: 9), width: 900)
        #expect(rows.allSatisfy { $0.count > 1 })
    }

    @Test func everyPhotoAppearsOnceInOrder() {
        for count in 0...40 {
            let ratios = (0..<count).map { [0.8, 1.5, 0.5, 1, 3][($0 * 7 + count) % 5] }
            for width in [280, phone, 440, 1_000] {
                #expect(PhotoRows.arrange(ratios, width: width).flatMap { Array($0) } == Array(0..<count))
            }
        }
        #expect(PhotoRows.arrange([0.8], width: 0).isEmpty)
    }

    @Test func extremeAndUnreadableShapesAreLimited() {
        #expect(PhotoRows.ratio(width: 1080, height: 1350) == 0.8)
        #expect(PhotoRows.ratio(width: 100, height: 9_000) == 0.5)
        #expect(PhotoRows.ratio(width: 9_000, height: 100) == 3)
        #expect(PhotoRows.ratio(width: 0, height: 0) == 1)
    }
}
