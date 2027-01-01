package org.localsend.localsend_app

import android.app.*
import android.content.*
import android.database.ContentObserver
import android.net.ConnectivityManager
import android.net.Network
import android.os.*
import android.provider.MediaStore.Images.Media
import java.io.File
import org.json.JSONObject

internal fun Context.cameraTarget(): String? =
    getSharedPreferences("FlutterSharedPreferences", Context.MODE_PRIVATE)
        .getString("flutter.relay_routes", null)?.let { raw ->
            runCatching { JSONObject(raw).opt("camera") as? String }.getOrNull()
        }

internal fun Context.watchCamera(enabled: Boolean) {
    val service = Intent(this, CameraService::class.java)
    val target = if (enabled) cameraTarget() else null
    if (target == null) stopService(service)
    else if (Build.VERSION.SDK_INT >= 30) startForegroundService(service.putExtra("target", target))
}

// Keep one Flutter engine for the UI, system shares and the bound transfer service.
class CameraTransfer : Service() {
    override fun onBind(intent: Intent): IBinder {
        RelayEngine.get(this)
        return Messenger(Handler(mainLooper) { msg ->
            val data = msg.data
            when (data.getString("event")) {
                "attach" -> {
                    RelayEngine.camera = msg.replyTo
                    RelayEngine.reportCamera()
                }
                "resume" -> RelayEngine.restoreCamera(data.getString("target"), data.getLong("since"), data.getLong("last"))
            }
            true
        }).binder
    }

    override fun onUnbind(intent: Intent): Boolean {
        RelayEngine.camera = null
        return false
    }
}

class CameraService : Service(), ServiceConnection {
    private val main = Handler(Looper.getMainLooper())
    private var target: String? = null
    private var ready = false
    private var transfer: Messenger? = null
    private var bound = false
    private var networkSince = System.currentTimeMillis()
    private var since = 0L
    private var last = 0L
    private val reports = Messenger(Handler(Looper.getMainLooper()) { msg ->
        if (msg.data.getString("target") != target) return@Handler true
        if (!ready) {
            if (last != 0L) send("resume") {
                putLong("since", since)
                putLong("last", last)
            }
            ready = true
        }
        if (msg.data.getLong("last") >= networkSince) {
            since = maxOf(networkSince, msg.data.getLong("since"))
            last = msg.data.getLong("last")
        }
        true
    })

    private fun send(event: String, fill: Bundle.() -> Unit = {}) {
        val link = transfer ?: return
        try {
            link.send(Message.obtain().apply {
                replyTo = reports
                data = Bundle().apply {
                    putString("event", event)
                    putString("target", this@CameraService.target)
                    fill()
                }
            })
        } catch (_: RemoteException) {
            disconnected()
        }
    }

    private val reconnect = Runnable {
        if (transfer != null) return@Runnable
        if (bound) unbindService(this)
        bound = runCatching { bindService(Intent(this, CameraTransfer::class.java), this, BIND_AUTO_CREATE) }.getOrDefault(false)
        if (!bound) {
            relayResult("请打开 LocalRelay 恢复拍照直传")
            stopSelf()
        }
    }

    override fun onServiceConnected(name: ComponentName, service: IBinder) {
        main.removeCallbacks(reconnect)
        transfer = Messenger(service)
        send("attach")
    }

    override fun onServiceDisconnected(name: ComponentName) = disconnected()
    override fun onBindingDied(name: ComponentName) = disconnected()

    private fun disconnected() {
        transfer = null
        ready = false
        // Some devices drop the binding after scheduling a restart.
        main.removeCallbacks(reconnect)
        main.postDelayed(reconnect, 1500)
    }

    private val networks by lazy { getSystemService(ConnectivityManager::class.java) }
    private val networkChanges = object : ConnectivityManager.NetworkCallback() {
        override fun onAvailable(network: Network) = changed()
        override fun onLost(network: Network) = changed()
        private fun changed() {
            networkSince = System.currentTimeMillis()
            last = 0
        }
    }
    override fun onBind(intent: Intent?) = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val next = intent?.getStringExtra("target")
        if (next == null) {
            stopSelf()
            return START_NOT_STICKY
        }
        if (next != target) {
            target = next
            last = 0
        }
        reconnect.run()
        if (!bound) return START_NOT_STICKY
        return START_REDELIVER_INTENT
    }

    override fun onCreate() {
        super.onCreate()
        startForeground(46, notice("camera", "拍照直传", "拍照直传 · 仅发送给指定的在线电脑").setOngoing(true).build())
        networks.registerDefaultNetworkCallback(networkChanges, main)
    }

    override fun onDestroy() {
        if (bound) unbindService(this)
        networks.unregisterNetworkCallback(networkChanges)
        main.removeCallbacksAndMessages(null)
        super.onDestroy()
    }
}

// Keep the observer with the sender. Some cameras reclaim the secondary service during capture.
internal class CameraWatcher(app: Context, val target: String) : ContextWrapper(app) {
    private val main = Handler(Looper.getMainLooper())
    @Volatile private var stopped = false
    private val networks = getSystemService(ConnectivityManager::class.java)
    private var current = networks.activeNetwork
    private var switched = false
    private val changes = object : ConnectivityManager.NetworkCallback() {
        override fun onAvailable(network: Network) = update(network)
        override fun onLost(network: Network) {
            if (current == network) update(null)
        }
        private fun update(network: Network?) {
            if (stopped || current == network) return
            switched = true
            current = network
            RelayEngine.command("cameraNetworkChanged")
        }
    }
    private val cameras by lazy {
        val system = android.content.pm.ApplicationInfo.FLAG_SYSTEM
        packageManager.queryIntentActivities(Intent(android.provider.MediaStore.ACTION_IMAGE_CAPTURE), 0)
            .map { it.activityInfo.applicationInfo }
            .filter { (it.flags and system) != 0 }
            .map { it.packageName }.toSet() + setOf("com.android.camera", "com.vivo.camera", "com.iqoo.camera")
    }

    private fun status(text: String) = main.post { RelayEngine.command("cameraStatus", text) }

    private val worker = HandlerThread("CameraChanges")
    private val observer: ContentObserver
    @Volatile private var start = System.currentTimeMillis()
    private data class Shot(val taken: Long, val size: Long, val modified: Long, val observed: Long, var sent: Boolean = false)
    private val shots = mutableMapOf<Long, Shot>()

    fun restore(since: Long, last: Long) {
        if (switched || since <= 0 || since > last || System.currentTimeMillis() - last !in 0L..30000L) return
        RelayEngine.command("cameraResume", listOf(target, since, last))
        start = minOf(start, since)
    }

    init {
        networks.registerDefaultNetworkCallback(changes, main)
        worker.start()
        val handler = Handler(worker.looper)
        var lastChange = 0L
        lateinit var scan: Runnable
        scan = Runnable {
            try {
                if (stopped) return@Runnable
                val permission = if (Build.VERSION.SDK_INT >= 33) android.Manifest.permission.READ_MEDIA_IMAGES
                    else android.Manifest.permission.READ_EXTERNAL_STORAGE
                if (checkSelfPermission(permission) != android.content.pm.PackageManager.PERMISSION_GRANTED) {
                    status("需要允许读取全部照片，请检查系统权限")
                    return@Runnable
                }
                val now = System.currentTimeMillis()
                val cutoff = maxOf(start, now - 120000)
                shots.entries.removeAll { it.value.taken < cutoff }
                val fields = arrayOf("_id", "_data", "datetaken", "owner_package_name", "relative_path", "_size", "width", "height")
                var settling = false
                contentResolver.query(Media.EXTERNAL_CONTENT_URI, fields,
                    "is_pending = 0 AND datetaken >= ? AND _size > 0",
                    arrayOf(cutoff.toString()),"datetaken ASC")?.use { c ->
                    while (c.moveToNext()) {
                        val id = c.getLong(0)
                        val path = c.getString(1) ?: continue
                        val previous = shots[id]
                        if (previous?.sent == true) continue
                        val directory = c.getString(4)?.trimEnd('/') ?: continue
                        if (!directory.equals("DCIM/Camera", ignoreCase = true)) continue
                        val file = File(path)
                        val taken = c.getLong(2)
                        if (taken > now || file.name.endsWith("_temp.jpg", true)) continue
                        val size = c.getLong(5)
                        if (!file.canRead() || file.length() != size) continue
                        val owner = c.getString(3)
                        if (owner !in cameras) {
                            // Some galleries hide the owner. Require camera metadata from this phone.
                            val localCapture = owner == null && runCatching {
                                val exif = android.media.ExifInterface(path)
                                exif.getAttribute("Model")?.trim()?.equals(Build.MODEL, true) == true &&
                                    !exif.getAttribute("DateTimeOriginal").isNullOrBlank() &&
                                    !exif.getAttribute("ExposureTime").isNullOrBlank()
                            }.getOrDefault(false)
                            if (!localCapture) {
                                status("无法确认照片来自本机相机，已跳过")
                                continue
                            }
                        }
                        val modified = file.lastModified()
                        if (previous == null || previous.size != size || previous.modified != modified || previous.taken != taken) {
                            lastChange = SystemClock.elapsedRealtime()
                            shots[id] = Shot(taken, size, modified, lastChange)
                            settling = true
                            continue
                        }
                        val elapsed = SystemClock.elapsedRealtime()
                        // vivo updates screen-sized JPEGs in place, one at a time during a burst.
                        val preview = Build.MANUFACTURER.equals("vivo", true) && minOf(c.getInt(6), c.getInt(7)) <= 1080
                        if (preview && now - taken < 30000 && (now - taken < 12000 || elapsed - lastChange < 6000)) continue
                        if (elapsed - previous.observed < 500) {
                            settling = true
                            continue
                        }
                        previous.sent = true
                        main.post {
                            if (!stopped) RelayEngine.command("photo", listOf(target, path, taken))
                        }
                    }
                }
                if (settling) {
                    handler.removeCallbacks(scan)
                    handler.postDelayed(scan, 550)
                }
            } catch (_: SecurityException) {
                status("请在系统设置中允许读取全部照片")
            } catch (_: Exception) { status("无法读取相机照片，请检查权限") }
        }
        observer = object : ContentObserver(handler) {
            override fun onChange(selfChange: Boolean) {
                handler.removeCallbacks(scan)
                handler.postDelayed(scan,180)
            }
        }
        contentResolver.registerContentObserver(android.net.Uri.parse("content://media"), true, observer)
        // Some camera apps publish a pending row without a second visible notification.
        handler.post(object : Runnable {
            override fun run() {
                scan.run()
                handler.postDelayed(this, 2500)
            }
        })
    }

    fun stop() {
        stopped = true
        networks.unregisterNetworkCallback(changes)
        contentResolver.unregisterContentObserver(observer)
        main.removeCallbacksAndMessages(null)
        worker.quitSafely()
    }
}

class TransferButton : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        if (RelayEngine.batch == null || intent.dataString != RelayEngine.batch) return
        val action = intent.action ?: return
        RelayEngine.command(action)
        if (action != "cancel") RelayEngine.display(context,action == "pause")
    }
}
