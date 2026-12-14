import SwiftUI
import WebKit
import SwiftliliKit

/// 极验（Geetest）验证。通过后回调 `GeetestResult`；关闭 / 出错回调 nil。
struct GeetestView: NSViewRepresentable {
    let captcha: LoginCaptchaPayload
    let onFinish: (GeetestResult?) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(captcha: captcha, onFinish: onFinish) }

    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.userContentController.add(context.coordinator, name: "geetest")
        let web = WKWebView(frame: .zero, configuration: config)
        web.setValue(false, forKey: "drawsBackground")
        if #available(macOS 11.0, *) { web.pageZoom = 0.9 }
        let c = captcha.geetest
        let html = """
        <html><head><meta name="viewport" content="width=device-width,initial-scale=1">
        <script src="https://static.geetest.com/static/tools/gt.js"></script>
        <style>body{margin:0;background:transparent;font:13px -apple-system;color:gray;text-align:center;padding-top:40px}.geetest_mask{background:transparent!important}</style></head>
        <body><div id="hint">正在加载验证…</div><script>
        function post(m){window.webkit.messageHandlers.geetest.postMessage(m)}
        try{
          initGeetest({gt:"\(c.gt)",challenge:"\(c.challenge)",offline:false,new_captcha:true,product:"bind",https:true},function(o){
            o.onReady(function(){document.getElementById("hint").style.display="none";o.verify()});
            o.onSuccess(function(){var r=o.getValidate();post({ok:true,challenge:r.geetest_challenge,validate:r.geetest_validate,seccode:r.geetest_seccode})});
            o.onError(function(){post({ok:false,error:"验证加载失败，请重试"})});
            o.onClose(function(){post({ok:false})});
          });
        }catch(e){post({ok:false,error:"验证组件加载失败，请检查网络"})}
        </script></body></html>
        """
        web.loadHTMLString(html, baseURL: URL(string: "https://www.bilibili.com"))
        return web
    }

    func updateNSView(_ nsView: WKWebView, context: Context) {}

    final class Coordinator: NSObject, WKScriptMessageHandler {
        let captcha: LoginCaptchaPayload
        let onFinish: (GeetestResult?) -> Void
        init(captcha: LoginCaptchaPayload, onFinish: @escaping (GeetestResult?) -> Void) {
            self.captcha = captcha; self.onFinish = onFinish
        }
        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            guard let body = message.body as? [String: Any] else { return }
            if body["ok"] as? Bool == true,
               let ch = body["challenge"] as? String, let v = body["validate"] as? String, let s = body["seccode"] as? String {
                onFinish(GeetestResult(token: captcha.token, challenge: ch, validate: v, seccode: s))
            } else {
                onFinish(nil)
            }
        }
    }
}
