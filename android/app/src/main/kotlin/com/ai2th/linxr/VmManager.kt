package com.ai2th.linxr

import android.app.ActivityManager
import android.content.Context
import android.content.SharedPreferences
import android.os.Build
import android.os.Environment
import android.os.PowerManager
import android.os.StatFs
import android.util.Log
import java.io.File
import java.io.FileOutputStream
import java.util.UUID
import java.util.zip.GZIPInputStream
import org.json.JSONArray
import org.json.JSONObject

class VmManager(private val context: Context) {
    companion object {
        private const val TAG = "VmManager"

        // Virtual disk size in GB. Must match DISK_SIZE_GB in scripts/_build_rootfs.sh
        // so the user.qcow2 overlay is the same size as the pre-expanded base filesystem.
        private const val VM_DISK_SIZE_GB = 4L

        // Alpine package mirror (Settings > Package mirror); see apkMirror().
        private const val DEFAULT_APK_MIRROR = "https://dl-cdn.alpinelinux.org/alpine"
        private val APK_MIRROR_RE = Regex("^https://[A-Za-z0-9.-]+(:[0-9]{1,5})?(/[A-Za-z0-9._~/-]*)?$")

        private const val SECRET_ROOT_PASSWORD = "root_password"
        private const val SECRET_SSH_PRIVATE_KEY = "ssh_private_key"

        // Host -> guest port forwards exposed through QEMU SLIRP.
        // These are the ports the Android host (and, when LAN access is enabled,
        // other devices on the same network) can reach inside the VM.
        private data class PortForward(val host: Int, val guest: Int, val desc: String)

        private val portForwards = listOf(
            PortForward(2222, 22, "SSH"),
            PortForward(7081, 7080, "Container API"),
            PortForward(8080, 8080, "HTTP / web apps"),
            PortForward(3000, 3000, "Node.js / React"),
            PortForward(8000, 8000, "Python / FastAPI"),
            PortForward(5000, 5000, "Flask"),
            PortForward(8443, 8443, "VS Code Server"),
            PortForward(9000, 9000, "Portainer"),
            PortForward(8088, 80, "HTTP (80 -> 8088)"),
            PortForward(11434, 11434, "Ollama AI"),
            PortForward(6080, 6080, "Virtual Desktop (Web noVNC)"),
            PortForward(5900, 5900, "Virtual Desktop (VNC Server)"),
        )

        // Host ports the app itself connects to. A custom forward on one of
        // these would silently replace it (SSH, the API, or the desktop viewer
        // would stop working), so they cannot be overridden.
        val RESERVED_HOST_PORTS = setOf(2222, 7081, 6080, 5900)
    }

    @Volatile private var vmProcess: Process? = null
    @Volatile private var isRunning = false
    fun isVmRunning(): Boolean = isRunning
    private var wakelock: PowerManager.WakeLock? = null

    private val filesDir: File get() = context.filesDir
    private val vmDir: File get() = File(filesDir, "vm")
    private val bootstrapDir: File get() = File(filesDir, "bootstrap")

    // QEMU binaries installed by Android's PackageManager into nativeLibraryDir
    // as .so files (exec_type SELinux label — safe to execute on Android 10+)
    // libqemu.so     = qemu-system-aarch64
    // libqemu_img.so = qemu-img
    private val nativeLibDir: File
        get() = File(context.applicationInfo.nativeLibraryDir)
    private val flutterPrefs: SharedPreferences
        get() = context.getSharedPreferences("FlutterSharedPreferences", Context.MODE_PRIVATE)

    // Bump when base.qcow2.gz changes (forces re-extraction on next launch)
    private val ASSETS_VERSION = "v52"

    var overrideVcpu: Int? = null
    var overrideRamMb: Int? = null

    private val appPrefs: SharedPreferences
        get() = context.getSharedPreferences("vm_app_prefs", Context.MODE_PRIVATE)

    private val token: String by lazy { getOrCreateToken() }

    val apiClient: VmApiClient by lazy { VmApiClient(token) }

    private val secrets: SecretStore by lazy { SecretStore(context) }

    /**
     * Per-install root password for the VM. Generated once, kept encrypted
     * with an Android Keystore key, and passed into the guest through QEMU
     * fw_cfg (opt/root_password); /sbin/init or init_bootstrap.sh applies it
     * with chpasswd on every boot. Replaces the root/alpine password that
     * every install used to share.
     */
    val rootPassword: String by lazy { getOrCreateRootPassword() }

    private fun getOrCreateRootPassword(): String {
        secrets.get(SECRET_ROOT_PASSWORD)?.takeIf { it.isNotEmpty() }?.let { return it }
        val pw = SecretStore.randomPassword()
        secrets.put(SECRET_ROOT_PASSWORD, pw)
        Log.d(TAG, "Generated a new per-install VM root password")
        return pw
    }

    /** OpenSSH private key the app uses for key login, or null if none was created. */
    fun getSshPrivateKey(): String? = secrets.get(SECRET_SSH_PRIVATE_KEY)

    /**
     * Asks the guest for a new app SSH key pair (the public half goes into
     * /root/.ssh/authorized_keys, the private half is returned and deleted in
     * the guest) and stores the private key in the Keystore-backed store.
     */
    fun createSshKey(): Boolean {
        val pem = apiClient.createAppSshKey()
        if (!pem.contains("PRIVATE KEY")) throw IllegalStateException("VM returned no private key")
        secrets.put(SECRET_SSH_PRIVATE_KEY, pem)
        return true
    }

    // Key-only login is passed to the guest only when the app holds a private
    // key, so turning it on can never lock the app out of its own VM.
    private fun sshKeyOnly(): Boolean =
        getFlutterBool("flutter.ssh_key_only", false) && getSshPrivateKey() != null

    fun getSshCredentials(): Map<String, Any?> = mapOf(
        "username" to "root",
        "password" to rootPassword,
        "privateKey" to getSshPrivateKey(),
        "keyOnly" to sshKeyOnly(),
    )

    private fun getOrCreateToken(): String {
        var t = appPrefs.getString("api_token", null)
        if (t == null) {
            t = UUID.randomUUID().toString()
            appPrefs.edit().putString("api_token", t).apply()
            Log.d(TAG, "Generated new API token")
        }
        return t
    }

    fun startContainer(
        image: String,
        name: String,
        cmd: List<String>,
        ports: List<Map<String, Any>> = emptyList(),
        env: List<Map<String, String>> = emptyList(),
        network: String = "host"
    ) = apiClient.startContainer(image, name, cmd, ports, env, network)

    fun stopContainer(name: String) = apiClient.stopContainer(name)

    fun startExistingContainer(name: String) = apiClient.startExistingContainer(name)

    fun restartContainer(name: String) = apiClient.restartContainer(name)

    fun deleteContainer(name: String) = apiClient.deleteContainer(name)

    fun updateContainer(name: String, restartPolicy: String?, memoryMb: Long?, cpus: Double?) =
        apiClient.updateContainer(name, restartPolicy, memoryMb, cpus)

    fun inspectContainer(name: String): Map<String, Any> = apiClient.inspectContainer(name)

    fun exportContainer(name: String): String = apiClient.exportContainer(name)

    fun importContainer(name: String, file: String): String = apiClient.importContainer(name, file)

    fun saveImage(image: String): String = apiClient.saveImage(image)

    fun loadImage(file: String): String = apiClient.loadImage(file)

    fun listImages(): List<Map<String, Any>> = apiClient.listImages()

    fun getContainerEngine(): Map<String, Any> = apiClient.getContainerEngine()

    fun setContainerEngine(mode: String): Map<String, Any> = apiClient.setContainerEngine(mode)

    fun listContainers(): List<Map<String, Any>> = apiClient.listContainers()

    fun getLogs(name: String, tail: Int): String = apiClient.getLogs(name, tail)

    fun vmExec(cmd: String): Map<String, Any> = apiClient.vmExec(cmd)

    fun checkHealth(): Boolean = apiClient.checkHealth()

    fun getSystemRelease(): Map<String, Any> = apiClient.getSystemRelease()

    // ── Virtual Desktop (GUI) ────────────────────────────────────────────────
    fun getDesktopStatus(): Map<String, Any> = apiClient.getDesktopStatus()
    fun startDesktop(resolution: String, wm: String): Map<String, Any> = apiClient.startDesktop(resolution, wm)
    fun stopDesktop(): Map<String, Any> = apiClient.stopDesktop()
    fun installDesktop(mode: String): Map<String, Any> = apiClient.installDesktop(mode)
    fun launchDesktopApp(app: String): Map<String, Any> = apiClient.launchDesktopApp(app)
    fun getDesktopLog(name: String, lines: Int): String = apiClient.getDesktopLog(name, lines)
    fun getBackendStatus(): Map<String, Any> =
        BackendRegistry.inspectAll(context, getFlutterString("flutter.vm_backend", "auto"))

    // ── Network / port forwarding ───────────────────────────────────────────

    fun getPortForwards(): List<Map<String, Any>> {
        val customs = getCustomPortForwards().filter { it.host !in RESERVED_HOST_PORTS }
        val customHostSet = customs.map { it.host }.toSet()
        val defaults = portForwards.filter { it.host !in customHostSet }.map {
            mapOf("host" to it.host, "guest" to it.guest, "desc" to it.desc, "custom" to false)
        }
        val customMaps = customs.map {
            mapOf("host" to it.host, "guest" to it.guest, "desc" to it.desc, "custom" to true)
        }
        return defaults + customMaps
    }

    fun addPortForward(host: Int, guest: Int, desc: String): List<Map<String, Any>> {
        val list = getCustomPortForwards()
        list.removeAll { it.host == host }
        list.add(PortForward(host, guest, desc.trim().ifEmpty { "Custom" }))
        setCustomPortForwards(list)
        return getPortForwards()
    }

    fun removePortForward(host: Int): List<Map<String, Any>> {
        val list = getCustomPortForwards()
        list.removeAll { it.host == host }
        setCustomPortForwards(list)
        return getPortForwards()
    }

    private fun getCustomPortForwards(): MutableList<PortForward> {
        val json = appPrefs.getString("custom_port_forwards", null) ?: return mutableListOf()
        return try {
            val arr = JSONArray(json)
            val list = mutableListOf<PortForward>()
            for (i in 0 until arr.length()) {
                val o = arr.getJSONObject(i)
                list.add(PortForward(o.getInt("host"), o.getInt("guest"), o.getString("desc")))
            }
            list
        } catch (e: Exception) {
            Log.w(TAG, "Failed to parse custom port forwards: ${e.message}")
            mutableListOf()
        }
    }

    private fun setCustomPortForwards(list: List<PortForward>) {
        val arr = JSONArray()
        for (pf in list) {
            arr.put(JSONObject().apply {
                put("host", pf.host)
                put("guest", pf.guest)
                put("desc", pf.desc)
            })
        }
        appPrefs.edit().putString("custom_port_forwards", arr.toString()).apply()
    }

    /**
     * Base URL of the Alpine mirror the guest writes into
     * /etc/apk/repositories (init_bootstrap.sh). Only https URLs of plain URL
     * characters are passed on; anything else falls back to the Alpine CDN.
     */
    fun apkMirror(): String {
        val pref = getFlutterString("flutter.apk_mirror", "").trim().trimEnd('/')
        return if (APK_MIRROR_RE.matches(pref)) pref else DEFAULT_APK_MIRROR
    }

    fun isLanAccessEnabled(): Boolean = getFlutterBool("flutter.lan_access", false)

    fun getLanIp(): String {
        return try {
            val interfaces = java.net.NetworkInterface.getNetworkInterfaces()
            while (interfaces.hasMoreElements()) {
                val ni = interfaces.nextElement()
                if (!ni.isUp || ni.isLoopback) continue
                val addrs = ni.inetAddresses
                while (addrs.hasMoreElements()) {
                    val addr = addrs.nextElement()
                    if (addr is java.net.Inet4Address && addr.isSiteLocalAddress) {
                        return addr.hostAddress ?: continue
                    }
                }
            }
            ""
        } catch (e: Exception) {
            Log.w(TAG, "getLanIp: ${e.message}")
            ""
        }
    }
    // -------------------------------------------------------------------------
    // Public API
    // -------------------------------------------------------------------------

    @Synchronized
    fun startVm() {
        Log.d(TAG, "startVm()")
        if (isRunning || vmProcess != null) {
            Log.d(TAG, "Stopping existing VM before restart")
            stopVm()
        }
        // Kill any orphaned QEMU from a previous process (e.g. after app restart)
        killOrphanQemu()
        // Acquire PARTIAL_WAKE_LOCK so QEMU keeps running when screen is off.
        // Without this, Android Doze/standby throttles or kills the process,
        // causing the VM to die minutes after the user locks their phone.
        val pm = context.getSystemService(Context.POWER_SERVICE) as PowerManager
        releaseWakelock() // never leak a previous lock
        wakelock = pm.newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "Linxr:VM")
        wakelock?.acquire(8 * 60 * 60 * 1000L) // 8-hour safety timeout

        try {
            val requestedBackend = BackendMode.fromId(getFlutterString("flutter.vm_backend", "auto"))
            val effectiveBackend = BackendRegistry.resolveEffective(requestedBackend, context)
            Log.d(TAG, "Starting VM with backend=${effectiveBackend.id} (requested=${requestedBackend.id})")
            launchQemu()
        } catch (e: Throwable) {
            // Do not keep the CPU awake (up to 8 h) for a VM that never started.
            releaseWakelock()
            throw e
        }
    }

    private fun releaseWakelock() {
        if (wakelock?.isHeld == true) wakelock?.release()
        wakelock = null
    }

    private fun launchQemu() {
        val freshExtraction = !assetsReady()
        if (freshExtraction) {
            Log.d(TAG, "Assets not ready, extracting...")
            extractAssets()
        } else {
            // Always re-extract bootstrap scripts to ensure they are up to date with the current APK
            runCatching { extractAsset("bootstrap/init_bootstrap.sh", File(bootstrapDir, "init_bootstrap.sh")) }
            runCatching { extractAsset("bootstrap/api_server.py", File(bootstrapDir, "api_server.py")) }
            runCatching { extractAsset("bootstrap/linxr-desktop.sh", File(bootstrapDir, "linxr-desktop.sh")) }
        }

        val qemuBin = resolveQemuBinary()
        var vcpu  = overrideVcpu ?: getFlutterInt("flutter.vcpu_count", dynamicVcpu())
        var ramMb = overrideRamMb ?: getFlutterInt("flutter.ram_mb", dynamicRamMb())
        if (isEmulator()) {
            Log.d(TAG, "Running on emulator: forcing vcpu=1, ram=512MB to conserve host resources")
            vcpu = 1
            ramMb = 512
        }

        val baseImage = File(vmDir, "base.qcow2")
        val userImage = File(vmDir, "user.qcow2")

        // Recreate overlay only when base changed or doesn't exist.
        // Persistent overlay preserves installed packages across reboots.
        if (freshExtraction || !userImage.exists()) {
            Log.d(TAG, "Creating fresh user.qcow2 (freshExtraction=$freshExtraction)")
            userImage.delete()
            createUserImage(userImage.absolutePath, baseImage.absolutePath)
        } else {
            Log.d(TAG, "Reusing existing user.qcow2 (state preserved)")
        }

        // Copy bootstrap files to the shared folder for guest VM access.
        // The API token is NOT written there: the shared folder is on external
        // storage that other apps with storage access can read, and the token
        // guards a root shell (/vm/exec). The guest reads it from fw_cfg or the
        // kernel command line instead (see api_server.py _load_token).
        val sharedDir = resolveSharedDir()
        if (sharedDir != null && sharedDir.exists() && sharedDir.canWrite()) {
            val guestBootstrapDir = File(sharedDir, "bootstrap")
            guestBootstrapDir.mkdirs()
            try {
                File(bootstrapDir, "init_bootstrap.sh").copyTo(File(guestBootstrapDir, "init_bootstrap.sh"), overwrite = true)
                File(bootstrapDir, "api_server.py").copyTo(File(guestBootstrapDir, "api_server.py"), overwrite = true)
                File(bootstrapDir, "linxr-desktop.sh").copyTo(File(guestBootstrapDir, "linxr-desktop.sh"), overwrite = true)
                // Remove the token file left by older versions.
                File(guestBootstrapDir, "token").delete()
                Log.d(TAG, "Successfully prepared guest bootstrap files in shared folder: ${guestBootstrapDir.absolutePath}")
            } catch (e: Exception) {
                Log.e(TAG, "Failed to prepare guest bootstrap files: ${e.message}", e)
            }
        }

        val cmd = buildQemuCommand(
            qemuBin   = qemuBin.absolutePath,
            baseImage = baseImage.absolutePath,
            userImage = userImage.absolutePath,
            vcpu      = vcpu,
            ramMb     = ramMb
        )
        // Redact the API token and root password: logcat is readable via adb
        // and bug reports.
        Log.d(TAG, "QEMU command: ${cmd.joinToString(" ").replace(token, "<redacted>").replace(rootPassword, "<redacted>")}")

        vmProcess = ProcessBuilder(cmd).apply {
            environment()["LD_LIBRARY_PATH"] = nativeLibDir.absolutePath
            environment()["BERBERIS_GUEST_LD_LIBRARY_PATH"] = nativeLibDir.absolutePath
            redirectErrorStream(true)
        }.start()

        // Persist PID so we can kill this QEMU if the app restarts before stopVm().
        // Use reflection: Process.pid() is Java 9+ but source compat is Java 8.
        // NEW-15: wrap reflection in try-catch — on Android 13 (API 33) ART runtime
        // the reflection can throw ClassCastException ("java.lang.UNIXProcess.pid []")
        // because UNIXProcess.pid() may return a long[] array instead of a boxed
        // Long on some platform versions. Without this catch, the exception
        // propagates to MainActivity as VM_START_ERROR and VmState sets _status='error'
        // even though QEMU successfully spawned. The QEMU stays running but the UI
        // wrongly reports "VM is not running". This is a non-fatal nicety — pid
        // persistence is for orphan QEMU kill on app restart, not for VM functionality.
        try {
            val pidObj = vmProcess?.javaClass?.getMethod("pid")?.invoke(vmProcess)
            val pidInt: Int = when (pidObj) {
                is Long -> pidObj.toInt()
                is Int -> pidObj
                is LongArray -> pidObj.firstOrNull()?.toInt() ?: 0
                is IntArray -> pidObj.firstOrNull() ?: 0
                else -> 0
            }
            if (pidInt > 0) File(filesDir, "vm.pid").writeText(pidInt.toString())
        } catch (e: Throwable) {
            Log.w(TAG, "pid reflection failed (non-fatal): ${e.javaClass.simpleName}: ${e.message}")
        }

        isRunning = true
        addLog("[Linxr] Starting Alpine Linux VM...")

        // Drain QEMU stdout/stderr on a daemon thread to prevent pipe buffer deadlock
        Thread {
            try {
                vmProcess?.inputStream?.bufferedReader()?.forEachLine { line ->
                    Log.d("QEMU", line)
                    addLog(line)
                }
            } catch (e: Exception) {
                Log.w(TAG, "QEMU output reader closed: ${e.message}")
            }
        }.apply { isDaemon = true; start() }

        Log.d(TAG, "VM process launched")
    }

    private val logBuffer = java.util.Collections.synchronizedList(mutableListOf<String>())

    fun getVmLogs(): List<String> {
        val result = mutableListOf<String>()
        synchronized(logBuffer) {
            result.addAll(logBuffer)
        }
        val serialFile = File(vmDir, "serial.log")
        if (serialFile.exists()) {
            try {
                val tail = ArrayDeque<String>(200)
                serialFile.bufferedReader().useLines { lines ->
                    for (line in lines) {
                        if (tail.size >= 200) tail.removeFirst()
                        tail.addLast(line)
                    }
                }
                result.addAll(tail)
            } catch (e: Exception) {
                // ignore concurrent read errors
            }
        }
        return result
    }

    fun clearVmLogs() {
        synchronized(logBuffer) { logBuffer.clear() }
        val serialFile = File(vmDir, "serial.log")
        if (serialFile.exists()) {
            runCatching { serialFile.writeText("") }
        }
    }

    private fun addLog(line: String) {
        synchronized(logBuffer) {
            if (logBuffer.size >= 500) logBuffer.removeAt(0)
            logBuffer.add(line)
        }
    }

    @Synchronized
    fun stopVm() {
        Log.d(TAG, "stopVm()")
        releaseWakelock()
        try {
            apiClient.vmExec("sync", shortTimeout = true)
        } catch (e: Exception) {
            Log.w(TAG, "Sync before stopVm failed or timed out: ${e.message}")
        }
        vmProcess?.let { proc ->
            proc.destroy()  // SIGTERM first
            if (!proc.waitFor(5, java.util.concurrent.TimeUnit.SECONDS)) {
                Log.w(TAG, "QEMU did not exit in 5s, force-killing")
                proc.destroyForcibly()
                proc.waitFor(2, java.util.concurrent.TimeUnit.SECONDS)
            }
        }
        vmProcess = null
        isRunning = false
        File(filesDir, "vm.pid").delete()
        Log.d(TAG, "VM stopped")
    }

    private fun killOrphanQemu() {
        val pidFile = File(filesDir, "vm.pid")
        if (!pidFile.exists()) return
        val pid = pidFile.readText().trim().toIntOrNull()
        pidFile.delete()
        if (pid == null) return
        // Verify PID still belongs to QEMU before killing — PIDs are recycled on Android.
        // Killing the wrong process (e.g. the app's own launcher) is catastrophic.
        val cmdlineFile = File("/proc/$pid/cmdline")
        if (!cmdlineFile.exists()) return
        val cmdline = cmdlineFile.readText().replace('\u0000', ' ')
        if (!cmdline.contains("qemu", ignoreCase = true)) {
            Log.w(TAG, "PID $pid is not QEMU (cmdline: $cmdline) — skipping kill")
            return
        }
        try {
            android.os.Process.killProcess(pid)
            Log.d(TAG, "Killed orphan QEMU PID $pid")
            Thread.sleep(500) // brief pause so the port is released
        } catch (e: Exception) {
            Log.w(TAG, "killOrphan: ${e.message}")
        }
    }

    @Synchronized
    fun getStatus(): String {
        val proc = vmProcess
        if (proc != null) {
            if (proc.isAlive) {
                return "running"
            } else {
                // QEMU exited on its own (crash, guest poweroff): drop the
                // wakelock that startVm() took and the foreground service
                // whose notification says the VM is running.
                Log.w(TAG, "QEMU exited with code ${proc.exitValue()}")
                isRunning = false
                vmProcess = null
                releaseWakelock()
                File(filesDir, "vm.pid").delete()
                runCatching { context.stopService(android.content.Intent(context, VmService::class.java)) }
                return "stopped"
            }
        }
        return "stopped"
    }

    // -------------------------------------------------------------------------
    // QEMU command builder
    // -------------------------------------------------------------------------

    private fun buildQemuCommand(
        qemuBin: String, baseImage: String, userImage: String,
        vcpu: Int, ramMb: Int
    ): List<String> {
        val cmd = mutableListOf<String>()
        cmd += qemuBin

        val isArm = isArm64()
        if (isArm) {
            cmd += listOf("-machine", "virt")
            cmd += listOf("-cpu", "cortex-a76")
        } else {
            cmd += listOf("-machine", "q35")
            cmd += listOf("-cpu", "qemu64")
        }

        // Multi-threaded TCG: one thread per vCPU — significantly faster boot and runtime.
        // On emulators, vcpu is capped to 1 so thread=multi does not starve the host.
        // tb-size=1024 (NEW-16): 4x larger translation block cache (was 256) reduces
        // JIT re-translation overhead, speeding up CPU-intensive workloads like npm/pip.
        cmd += listOf("-accel", "tcg,thread=multi,tb-size=1024")
        cmd += listOf("-overcommit", "mem-lock=off")

        cmd += listOf("-smp", vcpu.toString())
        cmd += listOf("-m", ramMb.toString())
        cmd += listOf("-drive", "if=none,file=${qemuOptEscape(userImage)},id=user,format=qcow2,cache=unsafe,file.locking=off")

        if (isArm) {
            cmd += listOf("-device", "virtio-blk-device,drive=user")
        } else {
            cmd += listOf("-device", "virtio-blk-pci,drive=user")
        }

        // SSH + Container API port forwards:
        // host 2222 -> guest 22 (SSH)
        // host 7081 -> guest 7080 (REST API)
        // SLIRP DNS override: bypass QEMU's single-threaded DNS proxy (10.0.2.3)
        // and advertise Cloudflare DNS (1.1.1.1) directly via DHCP.
        // Fixes npm install DNS timeouts and sshd reverse-lookup delays.
        // SSH, REST API, and web development port forwards for Chrome/browser:
        // host 2222  -> guest 22    (SSH)
        // host 7081  -> guest 7080  (REST API)
        // host 8080  -> guest 8080  (Nginx / web apps)
        // host 3000  -> guest 3000  (Node.js / React / Next.js)
        // host 8000  -> guest 8000  (Python / FastAPI / Django)
        // host 5000  -> guest 5000  (Flask / dev servers)
        // host 8443  -> guest 8443  (VS Code Server / code-server)
        // host 9000  -> guest 9000  (Portainer)
        // host 8088  -> guest 80    (HTTP port 80 mapped to 8088)
        // host 11434 -> guest 11434 (Ollama AI API)
        // Bind hostfwd to 0.0.0.0 (all interfaces) only when LAN access is enabled.
        // Default is loopback (127.0.0.1) so ports — especially SSH with the known
        // default root password — are not exposed to the local network.
        val bindHost = if (getFlutterBool("flutter.lan_access", false)) "0.0.0.0" else "127.0.0.1"
        val customForwards = getCustomPortForwards().filter { it.host !in RESERVED_HOST_PORTS }
        val allPortForwards = (customForwards + portForwards).distinctBy { it.host }
        val defaultPortForwards = allPortForwards.joinToString(",") { pf ->
            "hostfwd=tcp:$bindHost:${pf.host}-:${pf.guest}"
        }

        cmd += listOf("-netdev",
            "user,id=net0," +
            "ipv6=off," +
            "dns=8.8.8.8," +
            "dnssearch=lan," +
            defaultPortForwards
        )

        if (isArm) {
            cmd += listOf("-device", "virtio-net-device,netdev=net0")
            cmd += listOf("-device", "virtio-rng-device")
        } else {
            cmd += listOf("-device", "virtio-net-pci,netdev=net0,romfile=")
            cmd += listOf("-device", "virtio-rng-pci")
        }

        // Share Android external storage (/sdcard) with the VM via 9p.
        // The guest mounts it at /mnt/sdcard using an OpenRC service.
        // The path comes from the `flutter.sdcard_path` SharedPreferences key
        // (set by the Settings screen). Falls back to external storage root if
        // unset or unreadable; creates the configured directory if missing.
        val sharedDir = resolveSharedDir()
        if (sharedDir != null && sharedDir.exists() && sharedDir.canRead()) {
            cmd += listOf(
                "-fsdev", "local,id=sdcard,path=${qemuOptEscape(sharedDir.absolutePath)},security_model=none",
                "-device", "virtio-9p-${if (isArm) "device" else "pci"},fsdev=sdcard,mount_tag=sdcard"
            )
            Log.d(TAG, "Sharing ${sharedDir.absolutePath} via 9p")
        } else {
            Log.w(TAG, "External storage not readable; skipping 9p share")
        }
        val serialLog = File(vmDir, "serial.log")
        serialLog.delete()
        cmd += listOf("-display", "none")
        cmd += listOf("-serial", "file:${serialLog.absolutePath}")
        cmd += listOf("-fw_cfg", "name=opt/api_token,string=$token")
        // Per-install SSH credentials (read by /sbin/init and init_bootstrap.sh).
        // The password is alphanumeric, so it needs no QEMU option escaping.
        // Not added to the kernel command line: /proc/cmdline is world-readable.
        cmd += listOf("-fw_cfg", "name=opt/root_password,string=$rootPassword")
        cmd += listOf("-fw_cfg", "name=opt/ssh_key_only,string=${if (sshKeyOnly()) "1" else "0"}")
        cmd += listOf("-fw_cfg", "name=opt/apk_mirror,string=${qemuOptEscape(apkMirror())}")

        val kernel = File(vmDir, "vmlinuz-virt")
        val initrd  = File(vmDir, "initramfs-virt")
        if (kernel.exists() && initrd.exists()) {
            cmd += listOf("-kernel", kernel.absolutePath)
            cmd += listOf("-initrd", initrd.absolutePath)
            cmd += listOf("-append",
                "console=ttyAMA0 root=/dev/vda rootfstype=ext4 rootflags=ro,noatime,nodiratime " +
                "hostname=linxr modules=virtio_blk,virtio_mmio,virtio_net,ext4 nowatchdog " +
                "module.sig_enforce=0 cgroup_no_v1=all fastboot")
        }
        return cmd
    }

    // -------------------------------------------------------------------------
    // Asset extraction
    // -------------------------------------------------------------------------

    private fun assetsReady(): Boolean {
        val marker = File(filesDir, "assets_extracted.$ASSETS_VERSION")
        return marker.exists()
            && resolveQemuBinary().exists()
            && File(vmDir, "base.qcow2").exists()
            && File(vmDir, "vmlinuz-virt").exists()
            && File(vmDir, "initramfs-virt").exists()
    }

    private fun extractAssets() {
        // Remove old version markers
        filesDir.listFiles()?.filter { it.name.startsWith("assets_extracted.") }
            ?.forEach { it.delete() }

        vmDir.mkdirs()
        bootstrapDir.mkdirs()

        // Always re-extract base.qcow2 — this function is only called when
        // ASSETS_VERSION changed, so the old image must be replaced.
        val baseQcow2 = File(vmDir, "base.qcow2")
        baseQcow2.delete()
        try {
            extractAsset("vm/base.qcow2", baseQcow2)
            Log.d(TAG, "Extracted base.qcow2 (aapt2 pre-decompressed)")
        } catch (e: Exception) {
            Log.w(TAG, "Failed to extract uncompressed base.qcow2, trying compressed: ${e.message}")
            try {
                extractAndDecompress("vm/base.qcow2.gz", baseQcow2)
                Log.d(TAG, "Extracted + decompressed base.qcow2.gz")
            } catch (e2: Exception) {
                Log.e(TAG, "extractAssets failed: ${e2.message}", e2)
                throw e2
            }
        }

        // Always re-extract kernel files so they match the modules in base.qcow2.
        // Skipping this on "already exists" caused kernel/module version mismatches.
        listOf("vmlinuz-virt", "initramfs-virt").forEach { name ->
            val dest = File(vmDir, name)
            dest.delete()
            extractAsset("vm/$name", dest)
        }

        // Bootstrap script
        runCatching { extractAsset("bootstrap/init_bootstrap.sh", File(bootstrapDir, "init_bootstrap.sh")) }
            .onFailure { Log.w(TAG, "init_bootstrap.sh asset not found: ${it.message}") }
        runCatching { extractAsset("bootstrap/api_server.py", File(bootstrapDir, "api_server.py")) }
            .onFailure { Log.w(TAG, "api_server.py asset not found: ${it.message}") }
        runCatching { extractAsset("bootstrap/linxr-desktop.sh", File(bootstrapDir, "linxr-desktop.sh")) }
            .onFailure { Log.w(TAG, "linxr-desktop.sh asset not found: ${it.message}") }

        File(filesDir, "assets_extracted.$ASSETS_VERSION").createNewFile()
        Log.d(TAG, "Assets extracted ($ASSETS_VERSION)")
    }

    private fun extractAsset(assetPath: String, dest: File) {
        context.assets.open(assetPath).use { input ->
            FileOutputStream(dest).use { input.copyTo(it) }
        }
    }

    private fun extractAndDecompress(assetPath: String, dest: File) {
        context.assets.open(assetPath).use { raw ->
            GZIPInputStream(raw).use { gz ->
                FileOutputStream(dest).use { gz.copyTo(it) }
            }
        }
    }

    // -------------------------------------------------------------------------
    // qemu-img: create QCOW2 overlay
    // -------------------------------------------------------------------------

    private fun createUserImage(userImagePath: String, baseImagePath: String) {
        val qemuImg = File(nativeLibDir, "libqemu_img.so")
        if (!qemuImg.exists()) throw IllegalStateException(
            "libqemu_img.so not found in $nativeLibDir"
        )
        val prefDiskGb = getFlutterInt("flutter.disk_gb", 0).toLong()
        // availableOverlaySizeGb() caps the preference to free storage (minus
        // headroom) and never goes below the base filesystem size. Using the
        // raw preference let the sparse overlay promise more space than the
        // phone has, so the guest hit I/O errors once storage ran out.
        val sizeGb = availableOverlaySizeGb()
        Log.d(TAG, "Creating user.qcow2 with ${sizeGb}G virtual size (pref=${prefDiskGb}G)")
        val proc = ProcessBuilder(
            qemuImg.absolutePath, "create",
            "-f", "qcow2", "-b", baseImagePath, "-F", "qcow2",
            userImagePath, "${sizeGb}G"
        ).apply {
            environment()["LD_LIBRARY_PATH"] = nativeLibDir.absolutePath
            environment()["BERBERIS_GUEST_LD_LIBRARY_PATH"] = nativeLibDir.absolutePath
        }.start()
        // Drain stderr on a background thread before waitFor() to prevent
        // deadlock when qemu-img writes > ~64KB to stderr (pipe buffer fills).
        val stderrBuffer = StringBuilder()
        val drainer = Thread {
            try {
                stderrBuffer.append(proc.errorStream.bufferedReader().readText())
            } catch (_: Exception) { }
        }.apply { start() }
        val exitCode = proc.waitFor()
        drainer.join(5000) // wait up to 5s for stderr drain to complete
        if (exitCode != 0) {
            throw RuntimeException("qemu-img create failed (exit $exitCode): $stderrBuffer")
        }
        Log.d(TAG, "Created user.qcow2 at $userImagePath")
    }

    // Returns the virtual disk size in GB for the user.qcow2 overlay.
    // If the user set a disk size in Settings, use it (capped to available
    // storage). Otherwise fall back to VM_DISK_SIZE_GB, which matches the
    // pre-expanded base filesystem for a fast first boot.
    private fun availableOverlaySizeGb(): Long {
        val pref = getFlutterInt("flutter.disk_gb", 0).toLong()
        if (pref > 0) {
            return try {
                val stat = StatFs(filesDir.absolutePath)
                val availableGb = (stat.availableBlocksLong * stat.blockSizeLong) / (1024L * 1024 * 1024)
                pref.coerceAtMost(availableGb - 2L).coerceAtLeast(VM_DISK_SIZE_GB)
            } catch (_: Exception) {
                VM_DISK_SIZE_GB
            }
        }
        return VM_DISK_SIZE_GB
    }

    // Half of available cores, clamped to [2, 4] for multi-threaded TCG emulation
    private fun dynamicVcpu(): Int = (Runtime.getRuntime().availableProcessors() / 2).coerceIn(2, 4)

    // 25% of device total RAM in MB, clamped to [512, totalRam].
    private fun dynamicRamMb(): Int {
        return try {
            val info = ActivityManager.MemoryInfo()
            (context.getSystemService(Context.ACTIVITY_SERVICE) as ActivityManager)
                .getMemoryInfo(info)
            val totalMb = (info.totalMem / (1024L * 1024)).toInt()
            (totalMb / 4).coerceAtLeast(512)
        } catch (_: Exception) {
            1024
        }
    }

    fun resetStorage() {
        val userImage = File(vmDir, "user.qcow2")
        userImage.delete()
        Log.d(TAG, "user.qcow2 deleted — will be recreated with current disk_gb on next start")
    }

    fun getDeviceInfo(): Map<String, Any> {
        val cores = Runtime.getRuntime().availableProcessors()
        val ramInfo = ActivityManager.MemoryInfo()
        (context.getSystemService(Context.ACTIVITY_SERVICE) as ActivityManager)
            .getMemoryInfo(ramInfo)
        val totalRamMb = (ramInfo.totalMem / (1024L * 1024)).toInt()
        val stat = StatFs(filesDir.absolutePath)
        val freeStorageGb = ((stat.availableBlocksLong * stat.blockSizeLong) / (1024L * 1024 * 1024)).toInt()
        return mapOf(
            "cores"        to cores,
            "totalRamMb"   to totalRamMb,
            "freeStorageGb" to freeStorageGb,
            // Size createUserImage() uses when Settings is on "Auto".
            "autoDiskGb"   to VM_DISK_SIZE_GB.toInt()
        )
    }

    // -------------------------------------------------------------------------
    // Helpers
    // -------------------------------------------------------------------------

    private fun resolveQemuBinary(): File {
        val bin = File(nativeLibDir, "libqemu.so")
        if (!bin.exists()) throw IllegalStateException(
            "libqemu.so not found in $nativeLibDir"
        )
        return bin
    }

    // QEMU option values are comma-separated; a literal comma is written ",,".
    // Without this, a shared-folder path containing "," (chosen in Settings)
    // would inject extra -fsdev / -drive options.
    private fun qemuOptEscape(value: String): String = value.replace(",", ",,")

    private fun isArm64(): Boolean =
        Build.SUPPORTED_ABIS.any { it.startsWith("arm64") }

    private fun isEmulator(): Boolean {
        val finger = Build.FINGERPRINT
        return finger.startsWith("generic")
                || finger.startsWith("unknown")
                || Build.MODEL.contains("google_sdk")
                || Build.MODEL.contains("Emulator")
                || Build.MODEL.contains("Android SDK built for x86")
                || Build.PRODUCT.startsWith("sdk_gphone")
                || Build.PRODUCT.contains("sdk_gphone16k")
    }

    private fun getFlutterInt(key: String, default: Int): Int {
        // Flutter's shared_preferences plugin may store values as Int, Long,
        // or String depending on version and type. getString() returns null
        // for non-String entries, so inspect the actual stored value.
        return when (val value = flutterPrefs.all[key]) {
            is Int -> value
            is Long -> value.toInt()
            is String -> value.toIntOrNull() ?: default
            else -> default
        }
    }

    private fun getFlutterString(key: String, default: String): String {
        // Flutter's shared_preferences plugin stores strings as String entries;
        // getString() returns null if missing or if the underlying type is not
        // a String (e.g. Set<String> for List<String> prefs). We read .all
        // directly so we can also accept the edge case where a value is stored
        // under a non-String type.
        return when (val value = flutterPrefs.all[key]) {
            is String -> value
            else -> default
        }
    }

    private fun getFlutterBool(key: String, default: Boolean): Boolean {
        return when (val value = flutterPrefs.all[key]) {
            is Boolean -> value
            is String -> value.toBooleanStrictOrNull() ?: default
            else -> default
        }
    }

    /**
     * Whether the app currently has "All files access" (MANAGE_EXTERNAL_STORAGE).
     * Container management — and the app's 9p shared folder — depend on writing to
     * external storage outside the app-specific directory. On Android 11+ this
     * requires the user to grant "All files access" in system settings; on older
     * versions the legacy READ/WRITE_EXTERNAL_STORAGE permissions apply.
     */
    fun hasAllFilesAccess(): Boolean {
        return Build.VERSION.SDK_INT < Build.VERSION_CODES.R || Environment.isExternalStorageManager()
    }

    /**
     * Returns the directory that should be shared with the VM via 9p.
     * Reads `flutter.sdcard_path` from SharedPreferences (set by the Settings
     * screen). Falls back to `Environment.getExternalStorageDirectory()` when
     * the pref is unset, blank, or the configured path is unreadable.
     *
     * If a configured path is set but does not yet exist, it is created so
     * QEMU can pass it to `-fsdev local,path=...` without failing on a
     * missing directory.
     */
    private fun resolveSharedDir(): File? {
        val configured = getFlutterString("flutter.sdcard_path", "").trim()
        if (configured.isNotEmpty()) {
            val f = File(configured)
            if (!f.exists()) {
                val created = f.mkdirs()
                Log.d(TAG, "Configured sdcard path '$configured' missing, mkdirs=$created")
            }
            if (f.exists() && f.canRead()) {
                return f
            }
            Log.w(TAG, "Configured sdcard path '$configured' unreadable, falling back")
        }
        val defaultFolder = File(Environment.getExternalStorageDirectory(), "LinxrShare")
        if (!defaultFolder.exists()) defaultFolder.mkdirs()
        if (defaultFolder.exists() && defaultFolder.canRead()) {
            return defaultFolder
        }
        val fallback = Environment.getExternalStorageDirectory()
        if (fallback != null && !fallback.exists()) fallback.mkdirs()
        return fallback
    }
}
