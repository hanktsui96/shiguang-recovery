import Foundation

@main enum OpeningChecks {
    @MainActor static func main() throws {
        let resources = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let original = try Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[2]))
        let imageURL = resources.appendingPathComponent("Opening/summer.img")
        let before = try Data(contentsOf: imageURL)
        let root = 19 * 512
        precondition(before.count == 1_474_560 && before[root + 64] == 0xe5)
        precondition(String(decoding: before[(root + 32)..<(root + 43)], as: UTF8.self) == "IMG_0016JPG")
        precondition(String(decoding: before[(root + 96)..<(root + 107)], as: UTF8.self) == "IMG_0018JPG")
        precondition(!FileManager.default.fileExists(atPath: resources.appendingPathComponent("Opening/height.jpg").path))
        let story = OpeningStory()
        story.putBack(); story.search(); precondition(story.stage == .doorway)
        story.enterRoom(); story.powerOn(); story.finishBoot(); story.openAlbum()
        for photo in [SummerPhoto.soda, .lane] {
            story.open(photo); precondition(story.preview == photo)
            story.back(); precondition(story.preview == nil && story.stage == .album)
        }
        story.open(.height); precondition(story.stage == .disk)
        story.search(); story.searchFailed(); precondition(story.stage == .failed)
        story.search()
        let recovered = try OpeningDisk.recover(in: resources)
        precondition(recovered == original, "The same engine as the real scan must carve the exact missing photo")
        let after = try Data(contentsOf: imageURL)
        precondition(before == after)
        story.receive(recovered); precondition(story.stage == .candidate)
        story.putBack(); precondition(story.stage == .candidate)
        story.inspect(); precondition(story.stage == .foundPhoto && story.recoveredImage != nil)
        story.back(); story.inspect(); story.putBack(); precondition(story.stage == .restoredAlbum)
        story.open(.height); precondition(story.preview == .height)
        story.back(); story.finishAlbum(); precondition(story.stage == .reveal)
        print("PASS: real FAT12 deletion, exact PhotoRec output, current photos excluded, image unchanged, browse, retry, preview, restore and final reveal")
    }
}
