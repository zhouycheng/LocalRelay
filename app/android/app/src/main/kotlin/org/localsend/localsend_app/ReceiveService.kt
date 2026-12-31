package org.localsend.localsend_app

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.os.Build
import android.widget.Toast

internal fun Context.notice(channel: String, label: String, text: String): Notification.Builder {
    val manager = getSystemService(NotificationManager::class.java)
    val builder = if (Build.VERSION.SDK_INT >= 26) {
        manager.createNotificationChannel(NotificationChannel(channel, label, NotificationManager.IMPORTANCE_DEFAULT))
        Notification.Builder(this, channel)
    } else Notification.Builder(this)
    return builder.setSmallIcon(android.R.drawable.stat_sys_download_done)
        .setContentTitle("LocalRelay").setContentText(text)
        .setStyle(Notification.BigTextStyle().bigText(text))
        .setContentIntent(PendingIntent.getActivity(this, 1, Intent(this, MainActivity::class.java)
            .setAction(Intent.ACTION_MAIN), PendingIntent.FLAG_IMMUTABLE))
}

fun Context.relayResult(text: String) {
    val manager = getSystemService(NotificationManager::class.java)
    if (Build.VERSION.SDK_INT >= 24 && !manager.areNotificationsEnabled()) {
        Toast.makeText(this, text, Toast.LENGTH_LONG).show()
    } else {
        manager.notify(43, notice("results", "传输结果", text).setAutoCancel(true).build())
    }
}

class ReceiveService : Service() {
    override fun onBind(intent: Intent?) = null

    // Task removal can leave the shared Flutter engine alive during an outgoing transfer.
    override fun onTaskRemoved(rootIntent: Intent?) {
        RelayEngine.detach()
        stopSelf()
        super.onTaskRemoved(rootIntent)
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (intent?.action == "app.localrelay.STOP") {
            RelayEngine.command("stop")
            stopSelf()
            return START_NOT_STICKY
        }
        val stop = PendingIntent.getService(this, 2, Intent(this, ReceiveService::class.java)
            .setAction("app.localrelay.STOP"), PendingIntent.FLAG_IMMUTABLE)
        startForeground(42, notice("receive", "接收状态", "正在接收已绑定设备的文件")
            .setOngoing(true).addAction(android.R.drawable.ic_delete, "关闭接收", stop).build())
        return START_NOT_STICKY
    }
}
