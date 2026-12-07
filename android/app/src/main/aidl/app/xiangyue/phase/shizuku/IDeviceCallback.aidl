package app.xiangyue.phase.shizuku;
import android.os.Bundle;
oneway interface IDeviceCallback {
    void finished(in Bundle result);
    void stage(String event);
}
