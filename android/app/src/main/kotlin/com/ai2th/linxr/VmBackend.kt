package com.ai2th.linxr

import android.content.Context
import android.content.pm.PackageManager
import android.os.Build
import androidx.core.content.ContextCompat
import java.io.File

/**
 * Execution backend preference stored under `flutter.vm_backend`.
 */
enum class BackendMode(val id: String) {
    AUTO("auto"),
    QEMU("qemu"),
    AVF("avf"),
    UML("uml");

    companion object {
        fun fromId(id: String?): BackendMode = when (id?.trim()?.lowercase()) {
            "qemu" -> QEMU
            "avf" -> AVF
            "uml" -> UML
            else -> AUTO
        }
    }
}

/**
 * Hardware/runtime readiness status for one VM backend engine.
 */
data class BackendCapability(
    val mode: BackendMode,
    val title: String,
    val supported: Boolean,
    val ready: Boolean,
    val summary: String,
) {
    fun toMap(): Map<String, Any> = mapOf(
        "id" to mode.id,
        "title" to title,
        "supported" to supported,
        "ready" to ready,
        "summary" to summary,
    )
}

/**
 * Common abstraction for VM execution engines (`QEMU TCG`, `AVF / pKVM`, `ARM64 UML`).
 */
interface VmBackend {
    val mode: BackendMode
    fun probe(context: Context): BackendCapability
}

class QemuBackend : VmBackend {
    override val mode = BackendMode.QEMU

    override fun probe(context: Context): BackendCapability {
        val binExists = File(context.applicationInfo.nativeLibraryDir, "libqemu.so").exists()
        return BackendCapability(
            mode = mode,
            title = "QEMU TCG (Universal)",
            supported = true,
            ready = binExists,
            summary = if (binExists) {
                "Works on all Android 8+ arm64 devices with full root Docker & kernel support."
            } else {
                "libqemu.so binary missing from native libraries."
            },
        )
    }
}

class AvfBackend : VmBackend {
    override val mode = BackendMode.AVF

    override fun probe(context: Context): BackendCapability {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU) {
            return BackendCapability(
                mode = mode,
                title = "AVF / pKVM (Hardware VM)",
                supported = false,
                ready = false,
                summary = "Requires Android 13+ (API 33) with protected KVM.",
            )
        }
        val pm = context.packageManager
        val hasFeature = pm.hasSystemFeature("android.software.virtualization_framework")
        val hasKvm = File("/dev/kvm").exists()
        val hasPerm = ContextCompat.checkSelfPermission(
            context,
            "android.permission.MANAGE_VIRTUAL_MACHINE",
        ) == PackageManager.PERMISSION_GRANTED
        val supported = hasFeature || hasKvm
        val summary = when {
            !supported -> "Device ROM does not expose Android Virtualization Framework (/dev/kvm)."
            !hasPerm -> "Hardware virtualization present, but standard apps lack MANAGE_VIRTUAL_MACHINE permission on this ROM; using QEMU fallback."
            else -> "Hardware virtualization available and permitted (~95% native speed)."
        }
        return BackendCapability(
            mode = mode,
            title = "AVF / pKVM (Hardware VM)",
            supported = supported,
            ready = supported && hasPerm,
            summary = summary,
        )
    }
}

class UmlBackend : VmBackend {
    override val mode = BackendMode.UML

    override fun probe(context: Context): BackendCapability {
        val hasArm64 = Build.SUPPORTED_ABIS.any { it.startsWith("arm64") }
        val hasBinary = File(context.applicationInfo.nativeLibraryDir, "liblinux_uml.so").exists()
        val summary = when {
            !hasArm64 -> "ARM64 ABI required for User Mode Linux engine."
            !hasBinary -> "Experimental out-of-tree ARM64 UML kernel is not bundled yet; using QEMU fallback."
            else -> "Experimental User Mode Linux binary present."
        }
        return BackendCapability(
            mode = mode,
            title = "ARM64 UML (Experimental)",
            supported = hasArm64,
            ready = hasArm64 && hasBinary,
            summary = summary,
        )
    }
}

/**
 * Probes available VM engines and resolves `Auto` mode to the fastest ready engine.
 */
object BackendRegistry {
    private val engines: List<VmBackend> = listOf(
        QemuBackend(),
        AvfBackend(),
        UmlBackend(),
    )

    fun resolveEffective(requested: BackendMode, context: Context): BackendMode {
        val caps = engines.associate { it.mode to it.probe(context) }
        return when (requested) {
            BackendMode.AUTO -> {
                if (caps[BackendMode.AVF]?.ready == true) BackendMode.AVF else BackendMode.QEMU
            }
            BackendMode.AVF -> {
                if (caps[BackendMode.AVF]?.ready == true) BackendMode.AVF else BackendMode.QEMU
            }
            BackendMode.UML -> {
                if (caps[BackendMode.UML]?.ready == true) BackendMode.UML else BackendMode.QEMU
            }
            BackendMode.QEMU -> BackendMode.QEMU
        }
    }

    fun inspectAll(context: Context, requestedId: String?): Map<String, Any> {
        val requested = BackendMode.fromId(requestedId)
        val caps = engines.map { it.probe(context) }
        val effective = resolveEffective(requested, context)
        val effectiveTitle = caps.firstOrNull { it.mode == effective }?.title ?: "QEMU TCG (Universal)"
        return mapOf(
            "requested" to requested.id,
            "effective" to effective.id,
            "effectiveTitle" to effectiveTitle,
            "backends" to caps.map { it.toMap() },
        )
    }
}
