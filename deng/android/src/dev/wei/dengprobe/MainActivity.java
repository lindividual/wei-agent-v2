package dev.wei.dengprobe;

import android.app.Activity;
import android.os.Bundle;
import android.util.Log;
import android.webkit.JavascriptInterface;
import android.webkit.WebSettings;
import android.webkit.WebView;
import android.webkit.WebViewClient;

public class MainActivity extends Activity {
  private WebView webView;

  public static class PerfBridge {
    @JavascriptInterface
    public void report(String json) {
      Log.i("DengPerf", json);
    }
  }

  @Override
  protected void onCreate(Bundle state) {
    super.onCreate(state);
    WebView.setWebContentsDebuggingEnabled(true);
    webView = new WebView(this);
    WebSettings settings = webView.getSettings();
    settings.setJavaScriptEnabled(true);
    settings.setDomStorageEnabled(true);
    webView.addJavascriptInterface(new PerfBridge(), "DengPerf");
    webView.setWebViewClient(new WebViewClient());
    String url = "file:///android_asset/www/index.html";
    if (getIntent().getBooleanExtra("bench", true)) {
      url += "#bench";
    }
    webView.loadUrl(url);
    setContentView(webView);
  }

  @Override
  public void onBackPressed() {
    if (webView != null && webView.canGoBack()) {
      webView.goBack();
    } else {
      super.onBackPressed();
    }
  }
}
