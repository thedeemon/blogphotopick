import Adwaita

let app = Application(id: "com.example.PhotoPick")
var browser: PhotoBrowser?
app.onActivate {
    if browser == nil {
        browser = PhotoBrowser(application: app)
    }
    browser?.window.present()
}
app.onShutdown { browser?.recordCloseStage("application shutdown signal") }
app.run()
browser?.recordCloseStage("app.run() returned")
