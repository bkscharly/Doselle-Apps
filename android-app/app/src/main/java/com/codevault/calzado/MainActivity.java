package com.codevault.calzado;

import android.app.*;
import android.os.Bundle;
import android.content.*;
import android.net.Uri;
import android.print.PrintManager;
import android.util.Base64;
import android.webkit.*;
import android.widget.Toast;
import java.io.OutputStream;

public class MainActivity extends Activity {
    private WebView web;
    private ValueCallback<Uri[]> picker;
    private byte[] pendingExport;
    private static final int OPEN = 10, SAVE = 11;
    private static final String PAGE = "https://appassets.androidplatform.net/index.html";
    @Override public void onCreate(Bundle state) {
        super.onCreate(state);
        web = new WebView(this);
        setContentView(web);
        // Respect system bars, including Android 15 edge-to-edge enforcement.
        web.setOnApplyWindowInsetsListener((v, insets) -> {
            v.setPadding(insets.getSystemWindowInsetLeft(), insets.getSystemWindowInsetTop(),
                insets.getSystemWindowInsetRight(), insets.getSystemWindowInsetBottom());
            return insets;
        });
        web.getSettings().setJavaScriptEnabled(true);
        web.getSettings().setDomStorageEnabled(true);
        web.getSettings().setAllowFileAccess(false);
        web.getSettings().setAllowContentAccess(true);
        web.getSettings().setSupportMultipleWindows(true);
        web.addJavascriptInterface(new NativeActions(), "AndroidApp");
        web.setWebViewClient(new WebViewClient() {
            @Override public WebResourceResponse shouldInterceptRequest(WebView view, WebResourceRequest request) {
                if (PAGE.equals(request.getUrl().toString())) {
                    try { return new WebResourceResponse("text/html", "UTF-8", getAssets().open("index.html")); }
                    catch (Exception e) { return new WebResourceResponse("text/plain", "UTF-8", 500, "Missing asset", null, null); }
                }
                return new WebResourceResponse("text/plain", "UTF-8", 403, "Blocked", null, null);
            }
            @Override public boolean shouldOverrideUrlLoading(WebView view, WebResourceRequest request) {
                if (PAGE.equals(request.getUrl().toString())) return false;
                external(request.getUrl()); return true;
            }
        });
        web.setWebChromeClient(new WebChromeClient() {
            @Override public boolean onJsAlert(WebView v, String u, String message, JsResult result) {
                new AlertDialog.Builder(MainActivity.this).setMessage(message).setPositiveButton("Aceptar", (d,w)->result.confirm()).setOnCancelListener(d->result.cancel()).show(); return true;
            }
            @Override public boolean onJsConfirm(WebView v, String u, String message, JsResult result) {
                new AlertDialog.Builder(MainActivity.this).setMessage(message).setPositiveButton("Aceptar", (d,w)->result.confirm()).setNegativeButton("Cancelar",(d,w)->result.cancel()).setOnCancelListener(d->result.cancel()).show(); return true;
            }
            @Override public boolean onShowFileChooser(WebView v, ValueCallback<Uri[]> callback, FileChooserParams params) {
                if (picker != null) picker.onReceiveValue(null);
                picker = callback;
                Intent intent = new Intent(Intent.ACTION_OPEN_DOCUMENT).setType("application/json").addCategory(Intent.CATEGORY_OPENABLE);
                startActivityForResult(intent, OPEN); return true;
            }
        });
        web.loadUrl(PAGE);
    }
    private void external(Uri uri) {
        String scheme = uri.getScheme();
        if (!"https".equals(scheme) && !"http".equals(scheme)) return;
        try { startActivity(new Intent(Intent.ACTION_VIEW, uri).addCategory(Intent.CATEGORY_BROWSABLE)); }
        catch (ActivityNotFoundException e) { Toast.makeText(this,"No hay una aplicación para abrir el enlace",Toast.LENGTH_LONG).show(); }
    }
    private class NativeActions {
        @JavascriptInterface public void open(String url) { runOnUiThread(()->external(Uri.parse(url))); }
        @JavascriptInterface public void print() { runOnUiThread(()-> {
            PrintManager manager = (PrintManager)getSystemService(PRINT_SERVICE);
            manager.print("Reporte de calzado", web.createPrintDocumentAdapter("Reporte"), null);
        }); }
        @JavascriptInterface public void save(String name, String mime, String data) {
            // Bound memory usage; imported/exported customer data never leaves this device.
            if (data.length() > 28000000) { runOnUiThread(()->Toast.makeText(MainActivity.this,"El archivo supera el límite de 20 MB",Toast.LENGTH_LONG).show()); return; }
            byte[] bytes;
            try { bytes = Base64.decode(data, Base64.DEFAULT); } catch (IllegalArgumentException e) { return; }
            runOnUiThread(()-> {
                if (pendingExport != null) { Toast.makeText(MainActivity.this,"Finaliza el guardado anterior",Toast.LENGTH_SHORT).show(); return; }
                pendingExport = bytes;
                startActivityForResult(new Intent(Intent.ACTION_CREATE_DOCUMENT).addCategory(Intent.CATEGORY_OPENABLE)
                    .setType(mime).putExtra(Intent.EXTRA_TITLE,name), SAVE);
            });
        }
    }
    @Override protected void onActivityResult(int request, int result, Intent data) {
        super.onActivityResult(request,result,data);
        if (request == OPEN && picker != null) {
            picker.onReceiveValue(result == RESULT_OK && data != null && data.getData() != null ? new Uri[]{data.getData()} : null); picker=null;
        }
        if (request == SAVE) {
            if (result == RESULT_OK && data != null && data.getData() != null && pendingExport != null) {
                try (OutputStream out = getContentResolver().openOutputStream(data.getData())) {
                    if (out == null) throw new java.io.IOException();
                    out.write(pendingExport);
                    Toast.makeText(this,"Archivo guardado",Toast.LENGTH_SHORT).show();
                } catch (Exception e) { Toast.makeText(this,"No se pudo guardar el archivo",Toast.LENGTH_LONG).show(); }
            }
            pendingExport=null;
        }
    }
    @Override public void onBackPressed() { if (web.canGoBack()) web.goBack(); else super.onBackPressed(); }
    @Override protected void onDestroy() { if(picker!=null) picker.onReceiveValue(null); web.removeJavascriptInterface("AndroidApp"); web.destroy(); super.onDestroy(); }
}
