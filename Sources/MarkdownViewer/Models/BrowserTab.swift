import Foundation

/// An embedded browser tab showing a web page inside the app.
struct BrowserTab: Identifiable, Equatable {
    let id: UUID
    /// The page the tab opened with; further navigation stays inside the
    /// tab.
    let url: URL
    /// The review work unit the browser is nested under, if any; browsers
    /// without one appear as top-level tabs.
    let workUnitID: WorkUnit.ID?
    /// An optional sidebar tint the user picked for this tab.
    var colorHex: String?
    /// The name the user gave this tab, if any; the page title is shown when
    /// it is nil.
    var customTitle: String?
    /// The title the page reports. It keeps updating while a custom name is
    /// set, so clearing the name shows the current page title.
    var reportedTitle: String

    /// The tab label: the user's chosen name, or the reported page title.
    var title: String { customTitle ?? reportedTitle }

    init(id: UUID = UUID(),
         url: URL,
         workUnitID: WorkUnit.ID? = nil,
         colorHex: String? = nil,
         customTitle: String? = nil,
         title: String? = nil) {
        self.id = id
        self.url = url
        self.workUnitID = workUnitID
        self.colorHex = colorHex
        self.customTitle = customTitle
        self.reportedTitle = title ?? url.host ?? url.absoluteString
    }
}
