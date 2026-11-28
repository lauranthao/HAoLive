import SwiftUI

/// The app's filled text field: the same shape as the search
/// fields (secondary fill, controlCornerRadius), used by the
/// danmaku composers and the block-keyword field instead of the
/// system roundedBorder style, which is the only grey-bordered
/// outlier in dark mode.
struct FilledTextFieldStyle: TextFieldStyle {
    // NOTE: the protocol's label associated type is `_Label`
    // (underscore) — `Self.Label` does not exist and fails
    // conformance (primary #81). `swiftc -parse` cannot catch
    // this; only xcodebuild can.
    func _body(configuration: TextField<Self._Label>) -> some View {
        configuration
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(
                Color(.secondarySystemBackground),
                in: RoundedRectangle(cornerRadius: HaoLiveDesign.controlCornerRadius)
            )
    }
}

extension TextFieldStyle where Self == FilledTextFieldStyle {
    static var filled: FilledTextFieldStyle { FilledTextFieldStyle() }
}
