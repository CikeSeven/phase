package app.xiangyue.phase.shizuku;
import android.os.Bundle;
import android.os.IBinder;
import android.os.ParcelFileDescriptor;
import android.view.MotionEvent;
import android.view.Surface;
import app.xiangyue.phase.shizuku.IDeviceCallback;
interface IDeviceUserService {
    Bundle probe() = 0;
    void execute(in Bundle request, in ParcelFileDescriptor screenshot, IDeviceCallback callback, IBinder client) = 1;
    void cancel(String owner, String call) = 2;
    void release(String owner) = 3;
    Bundle attachPreviewSurface(String owner, in Surface surface) = 4;
    oneway void injectTouch(String owner, in MotionEvent event) = 5;
    oneway void injectKey(String owner, int keyCode) = 6;
    Bundle ensureInteractiveDisplay(String owner, String packageName, IBinder client) = 7;
    void destroy() = 16777114;
}
