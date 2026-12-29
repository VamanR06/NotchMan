import AppKit
import SwiftUI
import Testing
@testable import NotchKit

@MainActor @Suite struct StableMenuTests {
    @Test func rightClickMenusLeaveOtherClicksToTheRow() {
        #expect(MenuOpenerView.opens(.rightClick, type: .rightMouseDown, control: false))
        #expect(MenuOpenerView.opens(.rightClick, type: .leftMouseDown, control: true))
        #expect(!MenuOpenerView.opens(.rightClick, type: .leftMouseDown, control: false))
        #expect(!MenuOpenerView.opens(.rightClick, type: .mouseMoved, control: false))
        #expect(!MenuOpenerView.opens(.rightClick, type: nil, control: false))
    }

    @Test func clickMenusOpenOnClick() {
        #expect(MenuOpenerView.opens(.click, type: .leftMouseDown, control: false))
        #expect(!MenuOpenerView.opens(.click, type: .rightMouseDown, control: false))
        #expect(!MenuOpenerView.opens(.click, type: .scrollWheel, control: false))
    }
}
