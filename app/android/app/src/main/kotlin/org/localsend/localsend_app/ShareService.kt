package org.localsend.localsend_app

import android.app.*
import android.content.*
import android.content.pm.PackageManager
import android.net.Uri
import android.os.*
import android.provider.OpenableColumns
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.dart.DartExecutor
import io.flutter.plugin.common.MethodChannel
import java.io.File


// Both entry points must see the same route settings and transfer state.
internal object RelayEngine {
    private var engine: FlutterEngine? = null
    private lateinit var channel: MethodChannel
    private var ready = false
    private var attached = false
    var pending: (() -> Unit)? = null

    private var watcher: CameraWatcher? = null
    private fun observe(app: Context) {
        val target = if (Build.VERSION.SDK_INT >= 30) app.cameraTarget() else null
        if (watcher?.target == target) return
        watcher?.stop()
        watcher = target?.let { CameraWatcher(app, it) }
    }

    fun restoreCamera(target: String?, since: Long, last: Long) {
        watcher?.takeIf { it.target == target }?.restore(since, last)
    }

    var camera: Messenger? = null
    fun reportCamera(since: Long = 0, last: Long = 0) {
        if (ready) runCatching {
            camera?.send(Message.obtain().apply {
                data = Bundle().apply {
                    putString("target", watcher?.target)
                    putLong("since", since)
                    putLong("last", last)
                }
            })
        }
    }
    var batch: String? = null
    private var label = ""
    private var percent = 0
    private var paused = false
    var sharing = false
    val sources = java.util.concurrent.ConcurrentHashMap<String,String>()

    fun display(app: Context, hold: Boolean) {
        paused = hold
        val text = if (hold) "暂停后续文件 · $label" else label
        val b = app.notice("send","文件发送",text).setOngoing(true).setOnlyAlertOnce(true)
            .setProgress(100,percent,false)
        fun action(name: String,title: String) {
            val i = Intent(app,TransferButton::class.java).setAction(name).setData(Uri.parse(batch!!))
            b.addAction(android.R.drawable.ic_menu_send,title,PendingIntent.getBroadcast(app,0,i,PendingIntent.FLAG_IMMUTABLE))
        }
        if (hold) action("resume","继续传输") else action("pause","暂停传输")
        action("cancel","取消发送")
        app.getSystemService(NotificationManager::class.java).notify(if (sharing) 44 else 45,b.build())
    }

    fun command(name: String, args: Any? = null) {
        if (ready) channel.invokeMethod(name, args)
    }

    fun attach() {
        attached = true
        command("open")
    }

    fun detach() {
        attached = false
        command("stop")
    }

    fun send(args: List<String>, result: MethodChannel.Result) {
        val dispatch = { channel.invokeMethod("share", args, result) }
        if (ready) dispatch() else pending = dispatch
    }

    fun get(context: Context): FlutterEngine {
        engine?.let { return it }
        val app = context.applicationContext
        val next = FlutterEngine(app)
        channel = MethodChannel(next.dartExecutor.binaryMessenger, "localrelay/actions")
        channel.setMethodCallHandler { call, result ->
            val receiver = Intent(app, ReceiveService::class.java)
            try {
                when (call.method) {
                    "history" -> {
                        val paths = call.arguments as List<*>
                        Thread {
                            val data = paths.map { arg ->
                                val path = arg as? String ?: return@map null
                                val source = sources[path] ?: path.takeIf { it.startsWith("/storage/") }
                                val thumb = runCatching {
                                    if (Build.VERSION.SDK_INT < 29) return@runCatching null
                                    val bmp = android.media.ThumbnailUtils.createImageThumbnail(File(path),android.util.Size(220,220),null)
                                    val file = File(app.noBackupFilesDir,"lr-" + java.util.UUID.randomUUID()+".jpg")
                                    file.outputStream().use { bmp.compress(android.graphics.Bitmap.CompressFormat.JPEG,78,it) }
                                    bmp.recycle()
                                    file.path
                                }.getOrNull()
                                listOf(source,thumb)
                            }
                            Handler(app.mainLooper).post { result.success(data) }
                        }.start()
                        return@setMethodCallHandler
                    }
                    "watch" -> {
                        observe(app)
                        app.watchCamera(call.arguments == true)
                    }
                    "cameraOnline" -> {
                        val times = call.arguments as List<*>
                        reportCamera(times[0] as Long, times[1] as Long)
                    }
                    "progress" -> {
                        val args = call.arguments as List<*>
                        batch = "localrelay:" + args[0]
                        label = args[1] as String
                        percent = args[2] as Int
                        display(app,paused)
                    }
                    "finishProgress" -> {
                        batch = null
                        paused = false
                        app.getSystemService(NotificationManager::class.java).cancel(45)
                    }
                    "ready" -> {
                        observe(app)
                        ready = true
                        result.success(attached)
                        reportCamera()
                        pending?.invoke()
                        pending = null
                        return@setMethodCallHandler
                    }
                    "availableBytes" -> return@setMethodCallHandler result.success(
                        runCatching { StatFs(call.arguments as String).availableBytes }.getOrNull())
                    "start" -> if (attached) {
                        if (Build.VERSION.SDK_INT >= 26) app.startForegroundService(receiver) else app.startService(receiver)
                    } else error("No activity")
                    "stop" -> app.stopService(receiver)
                    "relayResult" -> app.relayResult(call.arguments as String)
                    else -> return@setMethodCallHandler result.notImplemented()
                }
                result.success(null)
            } catch (e: Exception) {
                result.error("RELAY", "服务启动失败", null)
            }
        }
        next.dartExecutor.executeDartEntrypoint(DartExecutor.DartEntrypoint.createDefault())
        engine = next
        return next
    }
}

class ShareActivity : Activity() {
    override fun onCreate(state: Bundle?) {
        super.onCreate(state)
        if (state == null) forward("--relay-default") else finish()
    }

    @Suppress("DEPRECATION")
    private fun forward(route: String) {
        try {
            val uris = when (intent.action) {
                Intent.ACTION_SEND -> listOfNotNull(intent.getParcelableExtra<Uri>(Intent.EXTRA_STREAM))
                Intent.ACTION_SEND_MULTIPLE -> intent.getParcelableArrayListExtra<Uri>(Intent.EXTRA_STREAM).orEmpty()
                else -> emptyList()
            }
            require(uris.isNotEmpty())
            val read = Intent.FLAG_GRANT_READ_URI_PERMISSION
            val batch = Intent(this, ShareService::class.java).setAction(route).addFlags(read)
            for (uri in uris) {
                require(uri.scheme == "content" && !uri.authority.isNullOrBlank())
                require(checkUriPermission(uri, android.os.Process.myPid(), android.os.Process.myUid(), read) == PackageManager.PERMISSION_GRANTED)
                require(packageManager.resolveContentProvider(uri.authority!!, 0)?.applicationInfo?.uid != applicationInfo.uid)
                batch.clipData?.addItem(ClipData.Item(uri)) ?: run { batch.clipData = ClipData.newRawUri("share", uri) }
            }
            if(cameraTarget()!=null) runCatching { watchCamera(true) }.onFailure { relayResult("直传未恢复，请打开 LocalRelay") }
            if (Build.VERSION.SDK_INT >= 26) startForegroundService(batch) else startService(batch)
        } catch (_: Exception) {
            relayResult("分享失败，请检查读取权限后重新分享")
        }
        finish()
        overridePendingTransition(0, 0)
    }
}

class ShareService : Service() {
    private val main = Handler(Looper.getMainLooper())
    @Volatile private var canceled = false
    private var busy = false
    private var sending = false
    private val timeout = Runnable {
        if (RelayEngine.pending != null) {
            RelayEngine.pending = null
            complete("发送初始化超时，请重新分享")
        }
    }
    private val staging by lazy { File(cacheDir, "localrelay-outgoing") }
    private val folder by lazy { File(staging, java.util.UUID.randomUUID().toString()) }

    override fun onBind(intent: Intent?) = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (intent?.action == "cancel") {
            canceled = true
            if (sending) {
                if (RelayEngine.pending != null) complete("已取消") else RelayEngine.command("cancel")
            } else if (!busy) stopSelf()
            return START_NOT_STICKY
        }
        if (busy) {
            relayResult("正在发送，请稍后重新分享")
            return START_NOT_STICKY
        }
        busy = true
        val cancel = PendingIntent.getService(this, 3, Intent(this, ShareService::class.java)
            .setAction("cancel"), PendingIntent.FLAG_IMMUTABLE)
        try {
            startForeground(44, notice("send", "文件发送", "正在准备和发送文件")
                .setOngoing(true).addAction(android.R.drawable.ic_delete, "取消发送", cancel).build())
            val clip = requireNotNull(intent?.clipData)
            val route = requireNotNull(intent?.action)
            RelayEngine.get(this)
            Thread {
                try {
                    // Only one batch runs at a time. Previous directories belong to interrupted shares.
                    staging.listFiles()?.forEach { it.deleteRecursively() }
                    val paths = (0 until clip.itemCount).map { copy(clip.getItemAt(it).uri!!, it) }
                    main.post {
                        if (canceled) return@post complete("已取消")
                        RelayEngine.sharing = true
                        sending = true
                        main.postDelayed(timeout, 30000)
                        RelayEngine.send(listOf(route) + paths, object : MethodChannel.Result {
                            override fun success(result: Any?) = complete(null)
                            override fun error(code: String, msg: String?, data: Any?) = complete("发送失败，请重新分享")
                            override fun notImplemented() = complete("发送服务不可用")
                        })
                    }
                } catch (_: Exception) {
                    main.post { complete(if (canceled) "已取消" else "读取失败，请检查文件权限或剩余空间") }
                }
            }.start()
        } catch (_: Exception) {
            complete("发送服务启动失败")
        }
        return START_NOT_STICKY
    }

    override fun onTimeout(startId: Int, fgsType: Int) {
        canceled = true
        if (sending && RelayEngine.pending == null) RelayEngine.command("cancel")
        complete("系统已停止长时间传输，请重新分享")
    }

    private fun copy(uri: Uri, index: Int): String {
        val name = contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use {
            if (it.moveToFirst()) it.getString(0) else null
        } ?: "file-$index"
        require(name.isNotBlank() && name == File(name).name && name != "." && name != "..")
        val dir = File(folder, index.toString())
        check(dir.mkdirs())
        val target = File(dir, name)
        requireNotNull(contentResolver.openInputStream(uri)).use { input ->
            target.outputStream().use { output ->
                val buffer = ByteArray(65536)
                while (true) {
                    check(!canceled)
                    val size = input.read(buffer)
                    if (size < 0) break
                    output.write(buffer, 0, size)
                }
            }
        }
        runCatching {
            contentResolver.query(uri, arrayOf("_data"), null,null,null)?.use {
                if(it.moveToFirst()) {
                    val original = File(it.getString(0)).canonicalFile
                    if(original.path.startsWith("/storage/") && original.name == name && original.length()==target.length())
                        RelayEngine.sources[target.absolutePath] = original.path
                }
            }
        }
        return target.absolutePath
    }

    private fun complete(message: String?) {
        main.removeCallbacks(timeout)
        RelayEngine.pending = null
        if (message != null) relayResult(message)
        RelayEngine.sources.clear()
        RelayEngine.sharing = false
        folder.deleteRecursively()
        stopSelf()
    }
}
