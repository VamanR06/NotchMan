import Foundation
import Testing
@testable import ChatApp

@Suite struct ScreenLookTests {
    @Test func knowsWhenARequestIsAboutTheScreen() {
        for request in ["Help me solve the problem on my screen", "what's this error", "explain this code",
                        "can you read this", "What am I looking at?", "solve this"] {
            #expect(ScreenLook.mentionsScreen(request), "\(request)")
        }
        for request in ["turn on dark mode", "what was the last Spurs game", "open Spotify"] {
            #expect(!ScreenLook.mentionsScreen(request), "\(request)")
        }
    }

    @Test func onlyScreenshotsIntoItsOwnFolderRunWithoutAsking() {
        let mine = ScreenLook.folder.appending(path: "screen.png").path
        #expect(ScreenLook.isScreenshot("screencapture -x -t png -D 1 \(mine)"))
        #expect(ScreenLook.isScreenshot("/usr/sbin/screencapture -x \"\(mine)\""))
        #expect(!ScreenLook.isScreenshot("screencapture -x ~/Desktop/shot.png"), "elsewhere asks")
        #expect(!ScreenLook.isScreenshot("screencapture -x \(mine); rm -rf ~"), "nothing chained")
        #expect(!ScreenLook.isScreenshot("ls \(mine)"))
    }
}
