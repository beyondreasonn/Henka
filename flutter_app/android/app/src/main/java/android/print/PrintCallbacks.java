package android.print;

/**
 * Bridge that exposes the framework's print result callbacks to app code.
 *
 * <p>{@link PrintDocumentAdapter.LayoutResultCallback} and
 * {@link PrintDocumentAdapter.WriteResultCallback} are public at runtime, but their constructors
 * are hidden from the Android SDK stubs, so apps cannot subclass them from their own package. This
 * thin helper lives in the {@code android.print} namespace and re-exposes the constructors with
 * public visibility. It is used only to drive the WebView print adapter directly while saving a
 * PDF to Henka's cache; no system print service or spooler is involved.
 */
public final class PrintCallbacks {
    private PrintCallbacks() {}

    public static abstract class LayoutCallback extends PrintDocumentAdapter.LayoutResultCallback {
        public LayoutCallback() {}
    }

    public static abstract class WriteCallback extends PrintDocumentAdapter.WriteResultCallback {
        public WriteCallback() {}
    }
}
