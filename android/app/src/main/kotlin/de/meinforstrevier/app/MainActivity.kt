package de.meinforstrevier.app

import android.content.ActivityNotFoundException
import android.content.Context
import android.content.Intent
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.net.Uri
import android.os.Build
import android.view.WindowManager
import androidx.documentfile.provider.DocumentFile
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

/// Kleine Schnittstelle zwischen der App und Android: Bildschirm wach halten,
/// Sicherungsordner (Storage Access Framework), Datei speichern, WLAN pruefen,
/// Geraeteinfo und Feedback-Mail.
class MainActivity : FlutterActivity() {
    private val channelName = "de.meinforstrevier.app/native"
    private val reqPickTree = 4101
    private val reqCreateDoc = 4102

    private var pendingResult: MethodChannel.Result? = null
    private var pendingBytes: ByteArray? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, channelName)
            .setMethodCallHandler { call, result ->
                try {
                    handle(call, result)
                } catch (e: Exception) {
                    result.error("native_error", e.message, null)
                }
            }
    }

    /// Fuehrt Dateizugriffe im Hintergrund aus (Cloud-Ordner koennen langsam sein).
    private fun background(result: MethodChannel.Result, block: () -> Any?) {
        Thread {
            try {
                val value = block()
                runOnUiThread { result.success(value) }
            } catch (e: Exception) {
                runOnUiThread { result.error("native_error", e.message, null) }
            }
        }.start()
    }

    private fun tree(call: MethodCall): DocumentFile {
        val uri = Uri.parse(call.argument<String>("tree"))
        return DocumentFile.fromTreeUri(this, uri)
            ?: throw IllegalStateException("Ordner nicht verfuegbar")
    }

    private fun handle(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "keepOn" -> {
                val on = call.argument<Boolean>("on") ?: false
                if (on) {
                    window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                } else {
                    window.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                }
                result.success(null)
            }

            "pickFolder" -> {
                pendingResult = result
                val intent = Intent(Intent.ACTION_OPEN_DOCUMENT_TREE).apply {
                    addFlags(
                        Intent.FLAG_GRANT_READ_URI_PERMISSION or
                            Intent.FLAG_GRANT_WRITE_URI_PERMISSION or
                            Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION
                    )
                }
                startActivityForResult(intent, reqPickTree)
            }

            "saveFile" -> {
                pendingResult = result
                pendingBytes = call.argument<ByteArray>("bytes")
                val intent = Intent(Intent.ACTION_CREATE_DOCUMENT).apply {
                    addCategory(Intent.CATEGORY_OPENABLE)
                    type = call.argument<String>("mime") ?: "application/octet-stream"
                    putExtra(Intent.EXTRA_TITLE, call.argument<String>("name") ?: "datei")
                }
                startActivityForResult(intent, reqCreateDoc)
            }

            "listFiles" -> background(result) {
                val dir = tree(call)
                val names = ArrayList<String>()
                for (f in dir.listFiles()) {
                    val n = f.name
                    if (n != null && f.isFile) names.add(n)
                }
                names
            }

            "writeFile" -> background(result) {
                val dir = tree(call)
                val name = call.argument<String>("name") ?: throw IllegalArgumentException("name")
                val mime = call.argument<String>("mime") ?: "application/octet-stream"
                val bytes = call.argument<ByteArray>("bytes") ?: ByteArray(0)
                dir.findFile(name)?.delete()
                val file = dir.createFile(mime, name)
                    ?: throw IllegalStateException("Datei konnte nicht angelegt werden")
                contentResolver.openOutputStream(file.uri, "wt")?.use { it.write(bytes) }
                true
            }

            "readFile" -> background(result) {
                val dir = tree(call)
                val name = call.argument<String>("name") ?: throw IllegalArgumentException("name")
                val file = dir.findFile(name)
                if (file == null) {
                    null
                } else {
                    contentResolver.openInputStream(file.uri)?.use { it.readBytes() }
                }
            }

            "deleteFile" -> background(result) {
                val dir = tree(call)
                val name = call.argument<String>("name") ?: throw IllegalArgumentException("name")
                dir.findFile(name)?.delete() ?: false
            }

            "isUnmeteredWifi" -> {
                val cm = getSystemService(Context.CONNECTIVITY_SERVICE) as ConnectivityManager
                val caps = cm.getNetworkCapabilities(cm.activeNetwork)
                val ok = caps != null &&
                    caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) &&
                    caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET) &&
                    caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_NOT_METERED)
                result.success(ok)
            }

            "appInfo" -> {
                val info = packageManager.getPackageInfo(packageName, 0)
                val code = if (Build.VERSION.SDK_INT >= 28) info.longVersionCode else 0L
                result.success(
                    mapOf(
                        "version" to (info.versionName ?: ""),
                        "build" to code.toString(),
                        "android" to Build.VERSION.RELEASE,
                        "sdk" to Build.VERSION.SDK_INT,
                        "manufacturer" to Build.MANUFACTURER,
                        "model" to Build.MODEL
                    )
                )
            }

            "dial" -> {
                val intent = Intent(
                    Intent.ACTION_DIAL,
                    Uri.parse("tel:" + (call.argument<String>("number") ?: "112"))
                )
                try {
                    startActivity(intent)
                    result.success(true)
                } catch (e: ActivityNotFoundException) {
                    result.success(false)
                }
            }

            "openUrl" -> {
                val intent = Intent(
                    Intent.ACTION_VIEW,
                    Uri.parse(call.argument<String>("url") ?: "")
                )
                try {
                    startActivity(intent)
                    result.success(true)
                } catch (e: Exception) {
                    result.success(false)
                }
            }

            "sendMail" -> {
                val intent = Intent(Intent.ACTION_SENDTO).apply {
                    data = Uri.parse("mailto:")
                    putExtra(Intent.EXTRA_EMAIL, arrayOf(call.argument<String>("to") ?: ""))
                    putExtra(Intent.EXTRA_SUBJECT, call.argument<String>("subject") ?: "")
                    putExtra(Intent.EXTRA_TEXT, call.argument<String>("body") ?: "")
                }
                try {
                    startActivity(intent)
                    result.success(true)
                } catch (e: ActivityNotFoundException) {
                    result.success(false)
                }
            }

            else -> result.notImplemented()
        }
    }

    @Deprecated("Deprecated in Java")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        val res = pendingResult
        if (requestCode == reqPickTree) {
            pendingResult = null
            val uri = data?.data
            if (resultCode == RESULT_OK && uri != null) {
                try {
                    contentResolver.takePersistableUriPermission(
                        uri,
                        Intent.FLAG_GRANT_READ_URI_PERMISSION or
                            Intent.FLAG_GRANT_WRITE_URI_PERMISSION
                    )
                } catch (e: Exception) {
                    // Berechtigung konnte nicht dauerhaft gesichert werden
                }
                res?.success(uri.toString())
            } else {
                res?.success(null)
            }
        } else if (requestCode == reqCreateDoc) {
            pendingResult = null
            val bytes = pendingBytes
            pendingBytes = null
            val uri = data?.data
            if (resultCode == RESULT_OK && uri != null && bytes != null) {
                Thread {
                    try {
                        contentResolver.openOutputStream(uri, "wt")?.use { it.write(bytes) }
                        runOnUiThread { res?.success(true) }
                    } catch (e: Exception) {
                        runOnUiThread { res?.error("native_error", e.message, null) }
                    }
                }.start()
            } else {
                res?.success(false)
            }
        }
    }
}
