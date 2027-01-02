import XCTest

final class NuomiADBUITests: XCTestCase {
    override func setUpWithError() throws { continueAfterFailure = false }

    private func snap(_ app: XCUIApplication, _ name: String) {
        let att = XCTAttachment(screenshot: app.screenshot())
        att.name = name
        att.lifetime = .keepAlways
        add(att)
    }

    private func dumpHierarchy(_ app: XCUIApplication, _ name: String) {
        let att = XCTAttachment(string: app.debugDescription)
        att.name = name
        att.lifetime = .keepAlways
        add(att)
    }

    // 文件选择器弹出来后，找它的取消按钮；找不到返回 nil
    private func waitForPicker(_ app: XCUIApplication) -> XCUIElement? {
        let cancel = app.buttons["取消"].firstMatch
        if cancel.waitForExistence(timeout: 30) { return cancel }
        return nil
    }

    func testFilePickerOpens() throws {
        let app = XCUIApplication()
        app.launch()
        XCTAssertTrue(app.staticTexts["ADB 调试助手"].waitForExistence(timeout: 15), "首页没出来")
        snap(app, "01-home")

        // 装 App -> 选择 APK 文件 -> 文件选择器必须弹出来
        let install = app.staticTexts["装 App"].firstMatch
        XCTAssertTrue(install.waitForExistence(timeout: 5), "找不到装 App 入口")
        install.tap()
        let pickAPK = app.buttons["选择 APK 文件"].firstMatch
        XCTAssertTrue(pickAPK.waitForExistence(timeout: 5), "装 App 页没有选择 APK 文件按钮")
        snap(app, "02-install")
        pickAPK.tap()
        let pickerCancel = waitForPicker(app)
        snap(app, "03-apk-picker")
        dumpHierarchy(app, "03-apk-picker-hierarchy")
        XCTAssertNotNil(pickerCancel, "点选择 APK 文件后文件选择器没弹出来")
        pickerCancel?.tap()

        // 回首页 -> 文件传输 -> 上传文件到车机 -> 文件选择器必须弹出来
        let back = app.buttons["返回"].firstMatch
        if back.waitForExistence(timeout: 5) { back.tap() }
        let files = app.staticTexts["文件传输"].firstMatch
        XCTAssertTrue(files.waitForExistence(timeout: 5), "找不到文件传输入口")
        files.tap()
        let upload = app.buttons["上传文件到车机"].firstMatch
        XCTAssertTrue(upload.waitForExistence(timeout: 5), "文件传输页没有上传按钮")
        snap(app, "04-files")
        upload.tap()
        let cancel2 = waitForPicker(app)
        snap(app, "05-upload-picker")
        dumpHierarchy(app, "05-upload-picker-hierarchy")
        XCTAssertNotNil(cancel2, "点上传文件到车机后文件选择器没弹出来")
        cancel2?.tap()
    }
}
