package com.ai2th.linxr

import android.Manifest
import android.content.pm.PackageManager
import android.content.Intent
import android.os.Build
import android.os.Bundle
import android.os.Environment
import android.provider.Settings
import android.util.Log
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat
import android.app.Activity
import android.net.Uri
import android.provider.DocumentsContract
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.Executors

class MainActivity : FlutterActivity() {
    companion object {
        private const val TAG = "LinxrMainActivity"
    }
    private val CHANNEL = "com.ai2th.linxr/vm"
    private val vmManager get() = (applicationContext as AlpineApp).vmManager
    private val executor = Executors.newCachedThreadPool()

    private val REQUEST_PERMISSIONS = 1001
    private val REQUEST_PICK_FOLDER = 1003
    private var pendingFolderResult: MethodChannel.Result? = null

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val permsToRequest = mutableListOf<String>()

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            if (ContextCompat.checkSelfPermission(this, Manifest.permission.POST_NOTIFICATIONS) !=
                PackageManager.PERMISSION_GRANTED) {
                permsToRequest.add(Manifest.permission.POST_NOTIFICATIONS)
            }
        }

        if (Build.VERSION.SDK_INT in Build.VERSION_CODES.M until Build.VERSION_CODES.TIRAMISU) {
            if (ContextCompat.checkSelfPermission(this, Manifest.permission.READ_EXTERNAL_STORAGE) !=
                PackageManager.PERMISSION_GRANTED) {
                permsToRequest.add(Manifest.permission.READ_EXTERNAL_STORAGE)
            }
        }

        if (permsToRequest.isNotEmpty()) {
            ActivityCompat.requestPermissions(
                this,
                permsToRequest.toTypedArray(),
                REQUEST_PERMISSIONS
            )
        }
    }

    override fun onResume() {
        super.onResume()
        // The foreground service stops itself when Android 15's 6-hour
        // dataSync limit is reached (VmService.onTimeout). Bringing the app to
        // the foreground resets that limit, so start it again while the VM runs.
        if (!VmService.isActive && vmManager.isVmRunning()) {
            executor.execute {
                if (vmManager.getStatus() == "running" && !VmService.isActive) {
                    runOnUiThread {
                        runCatching { startVmService() }
                            .onFailure { Log.w(TAG, "Could not restart VmService: ${it.message}") }
                    }
                }
            }
        }
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode == REQUEST_PERMISSIONS) {
            for (i in permissions.indices) {
                val granted = grantResults.getOrNull(i) == PackageManager.PERMISSION_GRANTED
                Log.i(TAG, "Permission ${permissions[i]} granted=$granted")
            }
        }
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "startVm" -> executor.execute {
                        try {
                            startVmService()
                            vmManager.startVm()
                            if (!isFinishing) runOnUiThread { result.success(null) }
                        } catch (e: Exception) {
                            // Don't leave a "VM is running" foreground notification
                            // (and the service) up when the VM failed to start.
                            runCatching { stopVmService() }
                            if (!isFinishing) runOnUiThread { result.error("VM_START_ERROR", e.message, null) }
                        }
                    }

                    "stopVm" -> executor.execute {
                        try {
                            vmManager.stopVm()
                            stopVmService()
                            if (!isFinishing) runOnUiThread { result.success(null) }
                        } catch (e: Exception) {
                            if (!isFinishing) runOnUiThread { result.error("VM_STOP_ERROR", e.message, null) }
                        }
                    }

                    "getVmStatus" -> executor.execute {
                        try {
                            val status = vmManager.getStatus()
                            if (!isFinishing) runOnUiThread { result.success(status) }
                        } catch (e: Exception) {
                            if (!isFinishing) runOnUiThread { result.success("unknown") }
                        }
                    }

                    "getDeviceInfo" -> executor.execute {
                        val info = try {
                            vmManager.getDeviceInfo()
                        } catch (e: Exception) {
                            mapOf("cores" to 4, "totalRamMb" to 4096, "freeStorageGb" to 32)
                        }
                        if (!isFinishing && !isDestroyed) runOnUiThread { result.success(info) }
                    }

                    "resetStorage" -> executor.execute {
                        try {
                            vmManager.stopVm()
                            stopVmService()
                            vmManager.resetStorage()
                            if (!isFinishing) runOnUiThread { result.success(null) }
                        } catch (e: Exception) {
                            if (!isFinishing) runOnUiThread { result.error("RESET_ERROR", e.message, null) }
                        }
                    }

                    "checkHealth" -> executor.execute {
                        try {
                            val healthy = vmManager.checkHealth()
                            if (!isFinishing) runOnUiThread { result.success(healthy) }
                        } catch (e: Exception) {
                            if (!isFinishing) runOnUiThread { result.success(false) }
                        }
                    }

                    "startContainer" -> executor.execute {
                        try {
                            val image = call.argument<String>("image")
                                ?: return@execute runOnUiThread {
                                    result.error("CONTAINER_START_ERROR", "image required", null)
                                }
                            val name = call.argument<String>("name")
                                ?: return@execute runOnUiThread {
                                    result.error("CONTAINER_START_ERROR", "name required", null)
                                }
                            val cmd = call.argument<List<String>>("cmd") ?: emptyList()
                            val ports = call.argument<List<Map<String, Any>>>("ports") ?: emptyList()
                            val env = call.argument<List<Map<String, String>>>("env") ?: emptyList()
                            val network = call.argument<String>("network") ?: "host"
                            vmManager.startContainer(image, name, cmd, ports, env, network)
                            if (!isFinishing) runOnUiThread { result.success(null) }
                        } catch (e: Exception) {
                            if (!isFinishing) runOnUiThread { result.error("CONTAINER_START_ERROR", e.message, null) }
                        }
                    }

                    "stopContainer" -> executor.execute {
                        try {
                            val name = call.argument<String>("name")
                                ?: return@execute runOnUiThread {
                                    result.error("CONTAINER_STOP_ERROR", "name required", null)
                                }
                            vmManager.stopContainer(name)
                            if (!isFinishing) runOnUiThread { result.success(null) }
                        } catch (e: Exception) {
                            if (!isFinishing) runOnUiThread { result.error("CONTAINER_STOP_ERROR", e.message, null) }
                        }
                    }

                    "listContainers" -> executor.execute {
                        try {
                            val containers = vmManager.listContainers()
                            if (!isFinishing) runOnUiThread { result.success(containers) }
                        } catch (e: Exception) {
                            if (!isFinishing) runOnUiThread { result.error("CONTAINER_LIST_ERROR", e.message, null) }
                        }
                    }

                    "getLogs" -> executor.execute {
                        try {
                            val name = call.argument<String>("name")
                                ?: return@execute runOnUiThread {
                                    result.error("LOGS_ERROR", "name required", null)
                                }
                            val tail = call.argument<Int>("tail") ?: 100
                            val logs = vmManager.getLogs(name, tail)
                            if (!isFinishing) runOnUiThread { result.success(logs) }
                        } catch (e: Exception) {
                            if (!isFinishing) runOnUiThread { result.error("LOGS_ERROR", e.message, null) }
                        }
                    }

                    "startExistingContainer" -> executor.execute {
                        try {
                            val name = call.argument<String>("name")
                                ?: return@execute runOnUiThread {
                                    result.error("CONTAINER_START_ERROR", "name required", null)
                                }
                            vmManager.startExistingContainer(name)
                            if (!isFinishing) runOnUiThread { result.success(null) }
                        } catch (e: Exception) {
                            if (!isFinishing) runOnUiThread { result.error("CONTAINER_START_ERROR", e.message, null) }
                        }
                    }

                    "restartContainer" -> executor.execute {
                        try {
                            val name = call.argument<String>("name")
                                ?: return@execute runOnUiThread {
                                    result.error("CONTAINER_RESTART_ERROR", "name required", null)
                                }
                            vmManager.restartContainer(name)
                            if (!isFinishing) runOnUiThread { result.success(null) }
                        } catch (e: Exception) {
                            if (!isFinishing) runOnUiThread { result.error("CONTAINER_RESTART_ERROR", e.message, null) }
                        }
                    }

                    "deleteContainer" -> executor.execute {
                        try {
                            val name = call.argument<String>("name")
                                ?: return@execute runOnUiThread {
                                    result.error("CONTAINER_DELETE_ERROR", "name required", null)
                                }
                            vmManager.deleteContainer(name)
                            if (!isFinishing) runOnUiThread { result.success(null) }
                        } catch (e: Exception) {
                            if (!isFinishing) runOnUiThread { result.error("CONTAINER_DELETE_ERROR", e.message, null) }
                        }
                    }

                    "updateContainer" -> executor.execute {
                        try {
                            val name = call.argument<String>("name")
                                ?: return@execute runOnUiThread {
                                    result.error("CONTAINER_UPDATE_ERROR", "name required", null)
                                }
                            val restartPolicy = call.argument<String>("restartPolicy")
                            val memoryMb = (call.argument<Number>("memoryMb"))?.toLong()
                            val cpus = call.argument<Double>("cpus")
                            vmManager.updateContainer(name, restartPolicy, memoryMb, cpus)
                            if (!isFinishing) runOnUiThread { result.success(null) }
                        } catch (e: Exception) {
                            if (!isFinishing) runOnUiThread { result.error("CONTAINER_UPDATE_ERROR", e.message, null) }
                        }
                    }

                    "inspectContainer" -> executor.execute {
                        try {
                            val name = call.argument<String>("name")
                                ?: return@execute runOnUiThread {
                                    result.error("CONTAINER_INSPECT_ERROR", "name required", null)
                                }
                            val info = vmManager.inspectContainer(name)
                            if (!isFinishing) runOnUiThread { result.success(info) }
                        } catch (e: Exception) {
                            if (!isFinishing) runOnUiThread { result.error("CONTAINER_INSPECT_ERROR", e.message, null) }
                        }
                    }

                    "exportContainer" -> executor.execute {
                        try {
                            val name = call.argument<String>("name")
                                ?: return@execute runOnUiThread {
                                    result.error("CONTAINER_EXPORT_ERROR", "name required", null)
                                }
                            val file = vmManager.exportContainer(name)
                            if (!isFinishing) runOnUiThread { result.success(file) }
                        } catch (e: Exception) {
                            if (!isFinishing) runOnUiThread { result.error("CONTAINER_EXPORT_ERROR", e.message, null) }
                        }
                    }

                    "importContainer" -> executor.execute {
                        try {
                            val name = call.argument<String>("name")
                                ?: return@execute runOnUiThread {
                                    result.error("CONTAINER_IMPORT_ERROR", "name required", null)
                                }
                            val file = call.argument<String>("file")
                                ?: return@execute runOnUiThread {
                                    result.error("CONTAINER_IMPORT_ERROR", "file required", null)
                                }
                            val output = vmManager.importContainer(name, file)
                            if (!isFinishing) runOnUiThread { result.success(output) }
                        } catch (e: Exception) {
                            if (!isFinishing) runOnUiThread { result.error("CONTAINER_IMPORT_ERROR", e.message, null) }
                        }
                    }

                    "saveImage" -> executor.execute {
                        try {
                            val image = call.argument<String>("image")
                                ?: return@execute runOnUiThread {
                                    result.error("IMAGE_SAVE_ERROR", "image required", null)
                                }
                            val file = vmManager.saveImage(image)
                            if (!isFinishing) runOnUiThread { result.success(file) }
                        } catch (e: Exception) {
                            if (!isFinishing) runOnUiThread { result.error("IMAGE_SAVE_ERROR", e.message, null) }
                        }
                    }

                    "loadImage" -> executor.execute {
                        try {
                            val file = call.argument<String>("file")
                                ?: return@execute runOnUiThread {
                                    result.error("IMAGE_LOAD_ERROR", "file required", null)
                                }
                            val output = vmManager.loadImage(file)
                            if (!isFinishing) runOnUiThread { result.success(output) }
                        } catch (e: Exception) {
                            if (!isFinishing) runOnUiThread { result.error("IMAGE_LOAD_ERROR", e.message, null) }
                        }
                    }

                    "listImages" -> executor.execute {
                        try {
                            val images = vmManager.listImages()
                            if (!isFinishing) runOnUiThread { result.success(images) }
                        } catch (e: Exception) {
                            if (!isFinishing) runOnUiThread { result.error("IMAGE_LIST_ERROR", e.message, null) }
                        }
                    }

                    "getPortForwards" -> executor.execute {
                        val forwards = vmManager.getPortForwards()
                        if (!isFinishing && !isDestroyed) runOnUiThread { result.success(forwards) }
                    }

                    "addPortForward" -> executor.execute {
                        val host = call.argument<Int>("host")
                        val guest = call.argument<Int>("guest")
                        val desc = call.argument<String>("desc") ?: ""
                        if (host == null || guest == null || host !in 1..65535 || guest !in 1..65535) {
                            if (!isFinishing && !isDestroyed) runOnUiThread {
                                result.error("PORT_ADD_ERROR", "host and guest ports must be 1-65535", null)
                            }
                        } else if (host in VmManager.RESERVED_HOST_PORTS) {
                            if (!isFinishing && !isDestroyed) runOnUiThread {
                                result.error("PORT_ADD_ERROR", "Host port $host is reserved by Linxr (SSH, VM API or Virtual Desktop)", null)
                            }
                        } else {
                            val ok = vmManager.addPortForward(host, guest, desc)
                            if (!isFinishing && !isDestroyed) runOnUiThread { result.success(ok) }
                        }
                    }

                    "removePortForward" -> executor.execute {
                        val host = call.argument<Int>("host")
                        if (host == null) {
                            if (!isFinishing && !isDestroyed) runOnUiThread {
                                result.error("PORT_REMOVE_ERROR", "host required", null)
                            }
                        } else {
                            val ok = vmManager.removePortForward(host)
                            if (!isFinishing && !isDestroyed) runOnUiThread { result.success(ok) }
                        }
                    }

                    "getLanIp" -> executor.execute {
                        val ip = vmManager.getLanIp()
                        if (!isFinishing && !isDestroyed) runOnUiThread { result.success(ip) }
                    }

                    "hasAllFilesAccess" -> {
                        result.success(vmManager.hasAllFilesAccess())
                    }

                    "getContainerEngine" -> executor.execute {
                        try {
                            val engine = vmManager.getContainerEngine()
                            if (!isFinishing) runOnUiThread { result.success(engine) }
                        } catch (e: Exception) {
                            if (!isFinishing) runOnUiThread { result.error("ENGINE_ERROR", e.message, null) }
                        }
                    }

                    "setContainerEngine" -> executor.execute {
                        try {
                            val mode = call.argument<String>("mode") ?: "fasttrack"
                            val engine = vmManager.setContainerEngine(mode)
                            if (!isFinishing) runOnUiThread { result.success(engine) }
                        } catch (e: Exception) {
                            if (!isFinishing) runOnUiThread { result.error("ENGINE_ERROR", e.message, null) }
                        }
                    }

                    "vmExec" -> executor.execute {
                        try {
                            val cmd = call.argument<String>("cmd")
                                ?: return@execute runOnUiThread {
                                    result.error("VM_EXEC_ERROR", "cmd required", null)
                                }
                            val output = vmManager.vmExec(cmd)
                            if (!isFinishing) runOnUiThread { result.success(output) }
                        } catch (e: Exception) {
                            if (!isFinishing) runOnUiThread { result.error("VM_EXEC_ERROR", e.message, null) }
                        }
                    }

                    "getVmLogs" -> executor.execute {
                        val logs = vmManager.getVmLogs()
                        if (!isFinishing && !isDestroyed) runOnUiThread { result.success(logs) }
                    }

                    "clearVmLogs" -> executor.execute {
                        vmManager.clearVmLogs()
                        if (!isFinishing && !isDestroyed) runOnUiThread { result.success(true) }
                    }

                    "getDesktopStatus" -> executor.execute {
                        try {
                            val status = vmManager.getDesktopStatus()
                            if (!isFinishing) runOnUiThread { result.success(status) }
                        } catch (e: Exception) {
                            if (!isFinishing) runOnUiThread { result.error("DESKTOP_STATUS_ERROR", e.message, null) }
                        }
                    }

                    "startDesktop" -> executor.execute {
                        try {
                            val res = call.argument<String>("resolution") ?: "1280x720"
                            val wm = call.argument<String>("wm") ?: "openbox"
                            val resMap = vmManager.startDesktop(res, wm)
                            if (!isFinishing) runOnUiThread { result.success(resMap) }
                        } catch (e: Exception) {
                            if (!isFinishing) runOnUiThread { result.error("DESKTOP_START_ERROR", e.message, null) }
                        }
                    }

                    "stopDesktop" -> executor.execute {
                        try {
                            val resMap = vmManager.stopDesktop()
                            if (!isFinishing) runOnUiThread { result.success(resMap) }
                        } catch (e: Exception) {
                            if (!isFinishing) runOnUiThread { result.error("DESKTOP_STOP_ERROR", e.message, null) }
                        }
                    }

                    "installDesktop" -> executor.execute {
                        try {
                            val mode = call.argument<String>("mode") ?: "lightweight"
                            val resMap = vmManager.installDesktop(mode)
                            if (!isFinishing) runOnUiThread { result.success(resMap) }
                        } catch (e: Exception) {
                            if (!isFinishing) runOnUiThread { result.error("DESKTOP_INSTALL_ERROR", e.message, null) }
                        }
                    }

                    "getDesktopLog" -> executor.execute {
                        try {
                            val name = call.argument<String>("name") ?: "all"
                            val lines = call.argument<Int>("lines") ?: 200
                            val text = vmManager.getDesktopLog(name, lines)
                            if (!isFinishing) runOnUiThread { result.success(text) }
                        } catch (e: Exception) {
                            if (!isFinishing) runOnUiThread { result.error("DESKTOP_LOG_ERROR", e.message, null) }
                        }
                    }

                    "launchDesktopApp" -> executor.execute {
                        try {
                            val app = call.argument<String>("app") ?: "terminal"
                            val resMap = vmManager.launchDesktopApp(app)
                            if (!isFinishing) runOnUiThread { result.success(resMap) }
                        } catch (e: Exception) {
                            if (!isFinishing) runOnUiThread { result.error("DESKTOP_APP_ERROR", e.message, null) }
                        }
                    }

                    "getBackendStatus" -> executor.execute {
                        val status = try {
                            vmManager.getBackendStatus()
                        } catch (e: Exception) {
                            mapOf(
                                "requested" to "auto",
                                "effective" to "qemu",
                                "effectiveTitle" to "QEMU TCG (Universal)",
                                "backends" to emptyList<Map<String, Any>>(),
                            )
                        }
                        if (!isFinishing && !isDestroyed) runOnUiThread { result.success(status) }
                    }

                    "getVmRelease" -> executor.execute {
                        try {
                            val info = vmManager.getSystemRelease()
                            if (!isFinishing) runOnUiThread { result.success(info) }
                        } catch (e: Exception) {
                            if (!isFinishing) runOnUiThread { result.error("VM_RELEASE_ERROR", e.message, null) }
                        }
                    }

                    "getSshCredentials" -> executor.execute {
                        try {
                            val creds = vmManager.getSshCredentials()
                            if (!isFinishing) runOnUiThread { result.success(creds) }
                        } catch (e: Exception) {
                            if (!isFinishing) runOnUiThread { result.error("SSH_CREDENTIALS_ERROR", e.message, null) }
                        }
                    }

                    "createSshKey" -> executor.execute {
                        try {
                            val ok = vmManager.createSshKey()
                            if (!isFinishing) runOnUiThread { result.success(ok) }
                        } catch (e: Exception) {
                            if (!isFinishing) runOnUiThread { result.error("SSH_KEY_ERROR", e.message, null) }
                        }
                    }

                    "pickFolder" -> {
                        pendingFolderResult?.success(null)
                        pendingFolderResult = result
                        try {
                            val intent = Intent(Intent.ACTION_OPEN_DOCUMENT_TREE)
                            intent.addFlags(
                                Intent.FLAG_GRANT_READ_URI_PERMISSION or
                                Intent.FLAG_GRANT_WRITE_URI_PERMISSION or
                                Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION
                            )
                            startActivityForResult(intent, REQUEST_PICK_FOLDER)
                        } catch (e: Exception) {
                            pendingFolderResult?.error("PICK_FOLDER_ERROR", e.message, null)
                            pendingFolderResult = null
                        }
                    }

                    "requestAllFilesAccess" -> {
                        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                            if (!Environment.isExternalStorageManager()) {
                                try {
                                    val intent = Intent(Settings.ACTION_MANAGE_APP_ALL_FILES_ACCESS_PERMISSION).apply {
                                        data = Uri.parse("package:$packageName")
                                    }
                                    startActivity(intent)
                                } catch (e: Exception) {
                                    val intent = Intent(Settings.ACTION_MANAGE_ALL_FILES_ACCESS_PERMISSION)
                                    startActivity(intent)
                                }
                                result.success(false)
                            } else {
                                result.success(true)
                            }
                        } else {
                            result.success(true)
                        }
                    }

                    else -> result.notImplemented()
                }
            }
    }

    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode == REQUEST_PICK_FOLDER) {
            if (resultCode == Activity.RESULT_OK && data?.data != null) {
                val uri = data.data!!
                runCatching {
                    val takeFlags = (data.flags) and
                        (Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_WRITE_URI_PERMISSION)
                    if (takeFlags != 0) {
                        contentResolver.takePersistableUriPermission(uri, takeFlags)
                    }
                }
                val path = parseDocumentTreeUri(uri)
                pendingFolderResult?.success(path)
            } else {
                pendingFolderResult?.success(null)
            }
            pendingFolderResult = null
        }
    }

    private fun parseDocumentTreeUri(uri: Uri): String? {
        return try {
            val docId = DocumentsContract.getTreeDocumentId(uri)
            val split = docId.split(":", limit = 2)
            val type = split[0]
            val sub = if (split.size > 1) split[1].trimStart('/') else ""
            when {
                type.equals("primary", ignoreCase = true) ->
                    if (sub.isNotEmpty()) "/storage/emulated/0/$sub" else "/storage/emulated/0"
                Regex("^[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}$").matches(type) ->
                    if (sub.isNotEmpty()) "/storage/$type/$sub" else "/storage/$type"
                else -> {
                    Log.w(TAG, "Unsupported SAF tree documentId: $docId")
                    null
                }
            }
        } catch (e: Exception) {
            Log.e(TAG, "Error parsing document tree URI: ${e.message}")
            null
        }
    }

    override fun onDestroy() {
        // Do not block the main thread waiting for in-flight calls (some wait
        // up to 40 min for an image pull): that froze the UI for up to 10 s and
        // risked an ANR. Interrupt them and let them finish in the background;
        // their results are dropped once the activity is finishing.
        executor.shutdownNow()
        super.onDestroy()
    }

    private fun startVmService() {
        val intent = Intent(this, VmService::class.java)
        startForegroundService(intent)
    }

    private fun stopVmService() {
        val intent = Intent(this, VmService::class.java)
        stopService(intent)
    }
}
