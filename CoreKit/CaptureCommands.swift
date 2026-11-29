public enum CaptureCommands {
    public static var all: [CommandDescriptor] { [
        .init("capture.edit", "截图标注"), .init("capture.copy", "静默截图"),
        .init("capture.ocr", "静默 OCR"), .init("capture.clipboardOCR", "识别剪贴板图片"),
        .init("capture.translate", "截图翻译"), .init("capture.selection", "划词翻译"),
        .init("capture.explain", "解释选中文字")
    ] }
}
