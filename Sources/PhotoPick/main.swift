import Adwaita

let app = Application(id: "com.thedeemon.BlogPhotoPick")
var browser: PhotoBrowser?
app.onActivate {
    if browser == nil {
        browser = PhotoBrowser(application: app)
    }
    browser?.window.present()
}
app.onShutdown { browser?.saveSettings() }
app.run()
