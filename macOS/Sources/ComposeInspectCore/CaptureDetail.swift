public enum CaptureDetail: String, CaseIterable, Sendable {
    case parameters, styles, interactions, viewport

    public var title: String {
        switch self {
        case .parameters: "组件参数"
        case .styles: "布局样式"
        case .interactions: "交互状态"
        case .viewport: "列表视口"
        }
    }
}
