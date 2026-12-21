import AppKit
import Metal
import XCTest
@testable import HarnessTerminalKit

/// Scroll up, select, copy, while a program such as Claude Code keeps redrawing the screen.
@MainActor
final class SelectWhileScrollingTests: XCTestCase {
    private func makeView(lines: Int = 60) throws -> (HarnessTerminalSurfaceView, NSWindow) {
        guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("Metal unavailable") }
        let view = HarnessTerminalSurfaceView()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 480), styleMask: [.titled],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        view.layoutSubtreeIfNeeded()
        view.testingResizeGrid(cols: 20, rows: 6)
        view.receive((0 ..< lines).map { "line \($0)" }.joined(separator: "\r\n"))
        view.testingWaitForEmulatorIdle()
        return (view, window)
    }

    private func event(_ type: NSEvent.EventType, at point: NSPoint, in window: NSWindow) -> NSEvent {
        NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                           context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
    }

    /// Let the parser finish without running the main-thread hop that follows it: the moment a
    /// wheel event or a click lands in while output is streaming.
    private func parseWithoutMainHop(_ view: HarnessTerminalSurfaceView, _ output: String, until done: (String) -> Bool) {
        view.receive(output)
        for _ in 0 ..< 400 {
            let bottom = view.emulatorSync { emulator in
                emulator.bufferLine(emulator.historyCount + emulator.rows - 1).map { $0.codepoint == 0 ? " " : String(Unicode.Scalar($0.codepoint)!) }.joined()
            }
            if done(bottom) { return }
            usleep(2000)
        }
        XCTFail("the output was never parsed")
    }

    func testScrollIsNotDroppedWhileAProgramRedraws() throws {
        let (view, window) = try makeView()
        defer { window.contentView = nil; window.close() }
        view.testingScrollBy(lines: 10)
        XCTAssertEqual(view.testingScrollPosition.offset, 10)
        parseWithoutMainHop(view, "\r\u{1B}[2Kredrawn") { $0.hasPrefix("redrawn") }
        view.testingScrollBy(lines: 5)
        XCTAssertEqual(view.testingScrollPosition.offset, 15, "a redraw of the bottom line must not swallow the scroll")
    }

    func testSelectionStartsWhileAProgramRedraws() throws {
        let (view, window) = try makeView()
        defer { window.contentView = nil; window.close() }
        view.testingScrollBy(lines: 20)
        parseWithoutMainHop(view, "\r\u{1B}[2Kredrawn") { $0.hasPrefix("redrawn") }
        view.testingSetSelection(anchor: (row: 0, column: 0), head: (row: 1, column: 6))
        XCTAssertEqual(view.testingSelectionText(), "line 34\nline 35", "text in history did not move, so it can be selected")
    }

    func testWheelDuringADragExtendsTheSelection() throws {
        let (view, window) = try makeView()
        defer { window.contentView = nil; window.close() }
        guard let start = view.testingWindowPoint(row: 3, column: 6) else { throw XCTSkip("Cell geometry unavailable") }
        view.mouseDown(with: event(.leftMouseDown, at: start, in: window))
        view.testingScrollBy(lines: 20)
        view.mouseUp(with: event(.leftMouseUp, at: start, in: window))
        let text = view.testingSelectionText() ?? ""
        XCTAssertTrue(text.contains("line 40") && text.contains("line 57"), "got: \(text)")
    }

    func testDraggingPastTheTopEdgeScrollsAndSelects() throws {
        let (view, window) = try makeView()
        defer { window.contentView = nil; window.close() }
        guard let start = view.testingWindowPoint(row: 3, column: 6) else { throw XCTSkip("Cell geometry unavailable") }
        let above = view.convert(NSPoint(x: 1, y: view.bounds.maxY + 80), to: nil)
        view.mouseDown(with: event(.leftMouseDown, at: start, in: window))
        view.mouseDragged(with: event(.leftMouseDragged, at: above, in: window))
        RunLoop.main.run(until: Date().addingTimeInterval(1.2)) // the pointer is held still outside the pane
        view.mouseUp(with: event(.leftMouseUp, at: above, in: window))
        let offset = view.testingScrollPosition.offset
        XCTAssertGreaterThan(offset, 6, "holding the drag above the pane keeps scrolling back")
        let text = view.testingSelectionText() ?? ""
        XCTAssertTrue(text.contains("line 57") && text.contains("line 45"), "got: \(text)")
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        XCTAssertEqual(view.testingScrollPosition.offset, offset, "releasing the button stops the scrolling")
    }

    func testDraggingBackInsideStopsTheScrolling() throws {
        let (view, window) = try makeView()
        defer { window.contentView = nil; window.close() }
        guard let start = view.testingWindowPoint(row: 3, column: 6) else { throw XCTSkip("Cell geometry unavailable") }
        let above = view.convert(NSPoint(x: 1, y: view.bounds.maxY + 80), to: nil)
        view.mouseDown(with: event(.leftMouseDown, at: start, in: window))
        view.mouseDragged(with: event(.leftMouseDragged, at: above, in: window))
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        view.mouseDragged(with: event(.leftMouseDragged, at: start, in: window))
        let offset = view.testingScrollPosition.offset
        RunLoop.main.run(until: Date().addingTimeInterval(0.4))
        XCTAssertEqual(view.testingScrollPosition.offset, offset)
        view.mouseUp(with: event(.leftMouseUp, at: start, in: window))
    }
}
