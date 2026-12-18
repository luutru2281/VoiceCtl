#!/bin/bash
set -e
mkdir -p '.'
cat > 'build.gradle.kts' <<'__VC_END__'
plugins {
    id("com.android.application") version "8.5.2" apply false
    id("org.jetbrains.kotlin.android") version "1.9.24" apply false
}
__VC_END__
mkdir -p '.'
cat > 'settings.gradle.kts' <<'__VC_END__'
pluginManagement { repositories { google(); mavenCentral(); gradlePluginPortal() } }
dependencyResolutionManagement { repositories { google(); mavenCentral() } }
rootProject.name = "VoiceCtl"
include(":app")
__VC_END__
mkdir -p '.'
cat > 'README.md' <<'__VC_END__'
# VoiceCtl – điều khiển giọng nói chỉ nghe chủ máy

Luồng: Mic -> Vosk (nhận dạng tiếng Việt offline) -> xác thực giọng chủ (embedding + cosine) -> CommandRouter -> điều khiển app.

## Thiết lập
1. Gradle (app): `implementation("com.alphacephei:vosk-android:0.3.47")`, `implementation("net.java.dev.jna:jna:5.13.0@aar")`,
   và AAR của sherpa-onnx (tải ở github.com/k2-fsa/sherpa-onnx/releases) vào `app/libs`.
2. assets/model-vn: giải nén `vosk-model-small-vn-0.4` (alphacephei.com/vosk/models).
3. assets/speaker.onnx: model speaker embedding (vd. 3dspeaker / wespeaker từ trang sherpa-onnx "speaker-recognition-models").
4. Chạy app -> "Đăng ký giọng chủ" (đọc 3 câu) -> cấp quyền "Truy cập thông báo" -> "Bắt đầu nghe".

## Lệnh mẫu
- "mở youtube" / "mở zalo"
- "phát nhạc", "tạm dừng", "bài tiếp theo", "bài trước"
- "<tên app> <lệnh>" -> gửi tới app đã đăng ký kết nối (xem dưới)

## App bên thứ ba "cho phép kết nối"
App khai báo receiver:
```xml
<receiver android:name=".VoiceCmdReceiver" android:exported="true">
  <intent-filter><action android:name="com.example.voicectl.COMMAND"/></intent-filter>
</receiver>
```
Nhận extra `text` (câu lệnh sau tên app). VoiceCtl tự tìm các app có receiver này.
__VC_END__
mkdir -p '.'
cat > '.gitignore' <<'__VC_END__'
build/
.gradle/
local.properties
__VC_END__
mkdir -p '.'
cat > 'gradle.properties' <<'__VC_END__'
android.useAndroidX=true
org.gradle.jvmargs=-Xmx2g
__VC_END__
mkdir -p 'app'
cat > 'app/build.gradle.kts' <<'__VC_END__'
plugins {
    id("com.android.application")
    id("org.jetbrains.kotlin.android")
}
android {
    namespace = "com.example.voicectl"
    compileSdk = 34
    defaultConfig {
        applicationId = "com.example.voicectl"
        minSdk = 26
        targetSdk = 34
        versionCode = 1
        versionName = "1.0"
    }
    compileOptions { sourceCompatibility = JavaVersion.VERSION_17; targetCompatibility = JavaVersion.VERSION_17 }
    kotlinOptions { jvmTarget = "17" }
    androidResources { noCompress += listOf("onnx") }
}
dependencies {
    implementation("com.alphacephei:vosk-android:0.3.47")
    implementation("net.java.dev.jna:jna:5.13.0@aar")
    implementation("org.jetbrains.kotlinx:kotlinx-coroutines-android:1.7.3")
    implementation(fileTree(mapOf("dir" to "libs", "include" to listOf("*.aar"))))
}
__VC_END__
mkdir -p 'app/src/main'
cat > 'app/src/main/AndroidManifest.xml' <<'__VC_END__'
<manifest xmlns:android="http://schemas.android.com/apk/res/android">
  <uses-permission android:name="android.permission.RECORD_AUDIO"/>
  <uses-permission android:name="android.permission.FOREGROUND_SERVICE"/>
  <uses-permission android:name="android.permission.FOREGROUND_SERVICE_MICROPHONE"/>
  <uses-permission android:name="android.permission.POST_NOTIFICATIONS"/>
  <queries>
    <intent><action android:name="android.intent.action.MAIN"/><category android:name="android.intent.category.LAUNCHER"/></intent>
    <intent><action android:name="com.example.voicectl.COMMAND"/></intent>
  </queries>
  <application android:label="VoiceCtl">
    <activity android:name=".MainActivity" android:exported="true">
      <intent-filter><action android:name="android.intent.action.MAIN"/><category android:name="android.intent.category.LAUNCHER"/></intent-filter>
    </activity>
    <service android:name=".VoiceService" android:foregroundServiceType="microphone" android:exported="false"/>
    <service android:name=".MediaListener" android:exported="true"
        android:permission="android.permission.BIND_NOTIFICATION_LISTENER_SERVICE">
      <intent-filter><action android:name="android.service.notification.NotificationListenerService"/></intent-filter>
    </service>
  </application>
</manifest>
__VC_END__
mkdir -p 'app/src/main/java/com/example/voicectl'
cat > 'app/src/main/java/com/example/voicectl/MainActivity.kt' <<'__VC_END__'
package com.example.voicectl

import android.Manifest
import android.app.Activity
import android.content.Intent
import android.media.AudioFormat
import android.media.AudioRecord
import android.media.MediaRecorder
import android.os.Bundle
import android.provider.Settings
import android.widget.*

class MainActivity : Activity() {
    private val phrases = listOf("Xin chào, tôi là chủ của chiếc điện thoại này",
        "Hãy mở nhạc và điều khiển ứng dụng giúp tôi", "Chỉ nghe lệnh của giọng nói tôi mà thôi")
    private lateinit var status: TextView
    private lateinit var logView: TextView

    override fun onCreate(b: Bundle?) {
        super.onCreate(b)
        requestPermissions(arrayOf(Manifest.permission.RECORD_AUDIO, Manifest.permission.POST_NOTIFICATIONS), 1)
        status = TextView(this); logView = TextView(this).apply { textSize = 13f }
        fun btn(t: String, f: () -> Unit) = Button(this).apply { text = t; setOnClickListener { f() } }
        fun thr(d: Float) { val v = SpeakerVerifier(this); v.threshold = (v.threshold + d).coerceIn(0f, 1f)
            status.text = "Ngưỡng giọng = %.2f".format(v.threshold) }
        setContentView(ScrollView(this).apply { addView(LinearLayout(this@MainActivity).apply {
            orientation = LinearLayout.VERTICAL; setPadding(48, 48, 48, 48)
            addView(status)
            addView(btn("Đăng ký giọng chủ") { enroll() })
            addView(btn("Cấp quyền truy cập thông báo") { startActivity(Intent(Settings.ACTION_NOTIFICATION_LISTENER_SETTINGS)) })
            addView(btn("Bắt đầu nghe") {
                if (SpeakerVerifier(this@MainActivity).hasOwner()) startForegroundService(Intent(this@MainActivity, VoiceService::class.java))
                else status.text = "Hãy đăng ký giọng chủ trước"
            })
            addView(btn("Dừng") { stopService(Intent(this@MainActivity, VoiceService::class.java)); Debug.log("Đã dừng") })
            addView(btn("Ngưỡng giọng: giảm 0.05 (dễ nhận chủ hơn)") { thr(-0.05f) })
            addView(btn("Ngưỡng giọng: tăng 0.05 (chặt hơn)") { thr(0.05f) })
            addView(TextView(this@MainActivity).apply { text = "\nNhật ký:" })
            addView(logView)
        }) })
        status.text = "Ngưỡng giọng = %.2f".format(SpeakerVerifier(this).threshold)
    }

    override fun onResume() { super.onResume()
        Debug.listener = { runOnUiThread { logView.text = Debug.text() } }; logView.text = Debug.text() }
    override fun onPause() { Debug.listener = null; super.onPause() }

    private fun enroll() = Thread {
        val v = SpeakerVerifier(this); val clips = ArrayList<ShortArray>()
        for ((i, p) in phrases.withIndex()) {
            runOnUiThread { status.text = "Đọc câu ${i + 1}/3:\n\"$p\"" }
            Thread.sleep(1500); clips.add(record(5))
        }
        v.enroll(clips); runOnUiThread { status.text = "Đã lưu giọng chủ ✓" }
    }.start()

    private fun record(sec: Int): ShortArray {
        val sr = 16000; val out = ShortArray(sr * sec)
        val ar = AudioRecord(MediaRecorder.AudioSource.VOICE_RECOGNITION, sr, AudioFormat.CHANNEL_IN_MONO,
            AudioFormat.ENCODING_PCM_16BIT, sr * 2)
        ar.startRecording(); var o = 0
        while (o < out.size) o += ar.read(out, o, out.size - o).coerceAtLeast(0)
        ar.stop(); ar.release(); return out
    }
}
__VC_END__
mkdir -p 'app/src/main/java/com/example/voicectl'
cat > 'app/src/main/java/com/example/voicectl/MediaListener.kt' <<'__VC_END__'
package com.example.voicectl

import android.service.notification.NotificationListenerService

/** Rỗng: chỉ cần để người dùng cấp quyền, giúp đọc MediaSession của các app nhạc/video. */
class MediaListener : NotificationListenerService()
__VC_END__
mkdir -p 'app/src/main/java/com/example/voicectl'
cat > 'app/src/main/java/com/example/voicectl/CommandRouter.kt' <<'__VC_END__'
package com.example.voicectl

import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.media.session.MediaSessionManager

class CommandRouter(private val ctx: Context) {
    private val pm = ctx.packageManager
    private fun norm(s: String) = s.lowercase().trim()

    private fun launchables() = pm.queryIntentActivities(
        Intent(Intent.ACTION_MAIN).addCategory(Intent.CATEGORY_LAUNCHER), 0
    ).map { norm(it.loadLabel(pm).toString()) to it.activityInfo.packageName }

    private fun connected() = pm.queryBroadcastReceivers(Intent(ACTION), 0).map {
        norm(it.activityInfo.applicationInfo.loadLabel(pm).toString()) to
            ComponentName(it.activityInfo.packageName, it.activityInfo.name)
    }

    fun handle(raw: String) {
        val t = norm(raw)
        connected().firstOrNull { t.startsWith(it.first) }?.let { (name, cn) ->
            ctx.sendBroadcast(Intent(ACTION).setComponent(cn).putExtra("text", t.removePrefix(name).trim()))
            Debug.log("  -> gửi tới app $name"); return
        }
        if (t.startsWith("mở ")) {
            val target = t.removePrefix("mở ").trim()
            val hit = launchables().firstOrNull { it.first.contains(target) }
            if (hit == null) { Debug.log("  Không tìm thấy app tên \"$target\""); return }
            pm.getLaunchIntentForPackage(hit.second)?.let { ctx.startActivity(it.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)) }
            Debug.log("  -> mở ${hit.first}"); return
        }
        val c = try {
            ctx.getSystemService(MediaSessionManager::class.java)
                .getActiveSessions(ComponentName(ctx, MediaListener::class.java)).firstOrNull()?.transportControls
        } catch (e: SecurityException) { Debug.log("  Thiếu quyền truy cập thông báo"); return }
        if (c == null) { Debug.log("  Không có app nhạc/video nào đang phát"); return }
        when {
            "tiếp theo" in t || "bài sau" in t -> { c.skipToNext(); Debug.log("  -> bài tiếp") }
            "bài trước" in t || "quay lại" in t -> { c.skipToPrevious(); Debug.log("  -> bài trước") }
            "tạm dừng" in t || "dừng" in t -> { c.pause(); Debug.log("  -> tạm dừng") }
            "phát" in t || "tiếp tục" in t -> { c.play(); Debug.log("  -> phát") }
            else -> Debug.log("  Không khớp lệnh nào")
        }
    }

    companion object { const val ACTION = "com.example.voicectl.COMMAND" }
}
__VC_END__
mkdir -p 'app/src/main/java/com/example/voicectl'
cat > 'app/src/main/java/com/example/voicectl/SpeakerVerifier.kt' <<'__VC_END__'
package com.example.voicectl

import android.content.Context
import com.k2fsa.sherpa.onnx.SpeakerEmbeddingExtractor
import com.k2fsa.sherpa.onnx.SpeakerEmbeddingExtractorConfig
import kotlin.math.sqrt

/** Xác thực người nói bằng embedding. Chỉnh API theo phiên bản sherpa-onnx bạn dùng. */
class SpeakerVerifier(private val ctx: Context) {
    private val prefs = ctx.getSharedPreferences("owner", Context.MODE_PRIVATE)
    private val extractor = SpeakerEmbeddingExtractor(
        ctx.assets, SpeakerEmbeddingExtractorConfig(model = "speaker.onnx", numThreads = 2)
    )
    var threshold: Float
        get() = prefs.getFloat("thr", 0.5f)
        set(v) { prefs.edit().putFloat("thr", v).apply() }

    private fun embed(pcm: ShortArray): FloatArray {
        val s = extractor.createStream()
        s.acceptWaveform(FloatArray(pcm.size) { pcm[it] / 32768f }, 16000)
        s.inputFinished()
        val e = extractor.compute(s); s.release(); return e
    }

    fun enroll(samples: List<ShortArray>) {
        val embs = samples.map { embed(it) }
        val avg = FloatArray(embs[0].size) { i -> embs.sumOf { it[i].toDouble() }.toFloat() / embs.size }
        prefs.edit().putString("emb", avg.joinToString(",")).apply()
    }

    fun hasOwner() = prefs.contains("emb")

    fun score(pcm: ShortArray): Float {
        val owner = prefs.getString("emb", null)?.split(",")?.map { it.toFloat() }?.toFloatArray() ?: return -1f
        return cosine(owner, embed(pcm))
    }

    private fun cosine(a: FloatArray, b: FloatArray): Float {
        var d = 0f; var na = 0f; var nb = 0f
        for (i in a.indices) { d += a[i] * b[i]; na += a[i] * a[i]; nb += b[i] * b[i] }
        return d / (sqrt(na) * sqrt(nb) + 1e-9f)
    }
}
__VC_END__
mkdir -p 'app/src/main/java/com/example/voicectl'
cat > 'app/src/main/java/com/example/voicectl/VoiceService.kt' <<'__VC_END__'
package com.example.voicectl

import android.app.*
import android.content.Intent
import android.media.AudioFormat
import android.media.AudioRecord
import android.media.MediaRecorder
import android.os.IBinder
import kotlinx.coroutines.*
import org.json.JSONObject
import org.vosk.Model
import org.vosk.Recognizer
import org.vosk.android.StorageService

class VoiceService : Service() {
    private val scope = CoroutineScope(Dispatchers.Default + SupervisorJob())

    override fun onStartCommand(i: Intent?, f: Int, id: Int): Int {
        val ch = "voicectl"
        getSystemService(NotificationManager::class.java)
            .createNotificationChannel(NotificationChannel(ch, "VoiceCtl", NotificationManager.IMPORTANCE_LOW))
        startForeground(1, Notification.Builder(this, ch).setContentTitle("VoiceCtl đang nghe")
            .setSmallIcon(android.R.drawable.ic_btn_speak_now).build())
        Debug.log("Đang tải model tiếng Việt (lần đầu hơi lâu)...")
        StorageService.unpack(this, "model-vn", "model",
            { model -> scope.launch { try { listen(model) } catch (t: Throwable) { Debug.log("LỖI: $t") } } },
            { Debug.log("LỖI tải model: $it") })
        return START_STICKY
    }

    private fun listen(model: Model) {
        val sr = 16000
        val rec = Recognizer(model, sr.toFloat())
        val verifier = SpeakerVerifier(this)
        val router = CommandRouter(this)
        val ar = AudioRecord(MediaRecorder.AudioSource.VOICE_RECOGNITION, sr, AudioFormat.CHANNEL_IN_MONO,
            AudioFormat.ENCODING_PCM_16BIT, maxOf(AudioRecord.getMinBufferSize(sr,
                AudioFormat.CHANNEL_IN_MONO, AudioFormat.ENCODING_PCM_16BIT), sr))
        if (ar.state != AudioRecord.STATE_INITIALIZED) { Debug.log("LỖI: không mở được micro (kiểm tra quyền)"); return }
        val buf = ShortArray(1600)
        val utt = ArrayList<Short>()
        ar.startRecording()
        Debug.log("Sẵn sàng. Hãy nói lệnh.")
        try {
            while (scope.isActive) {
                val n = ar.read(buf, 0, buf.size); if (n <= 0) continue
                for (k in 0 until n) utt.add(buf[k])
                if (utt.size > sr * 15) utt.clear()
                if (rec.acceptWaveForm(buf, n)) {
                    val text = JSONObject(rec.result).optString("text")
                    if (text.isNotBlank()) {
                        Debug.log("Nghe: \"$text\"")
                        val sc = verifier.score(utt.toShortArray())
                        val thr = verifier.threshold
                        if (utt.size >= sr && sc >= thr) {
                            Debug.log("  Giọng chủ OK (điểm %.2f ≥ %.2f)".format(sc, thr)); router.handle(text)
                        } else Debug.log("  BỊ TỪ CHỐI (điểm %.2f < %.2f)".format(sc, thr))
                    }
                    utt.clear()
                }
            }
        } finally { ar.stop(); ar.release() }
    }

    override fun onDestroy() { scope.cancel(); super.onDestroy() }
    override fun onBind(i: Intent?): IBinder? = null
}
__VC_END__
mkdir -p 'app/src/main/java/com/example/voicectl'
cat > 'app/src/main/java/com/example/voicectl/Debug.kt' <<'__VC_END__'
package com.example.voicectl

object Debug {
    private val lines = ArrayDeque<String>()
    @Volatile var listener: (() -> Unit)? = null
    @Synchronized fun log(s: String) { lines.addLast(s); while (lines.size > 14) lines.removeFirst(); listener?.invoke() }
    @Synchronized fun text() = lines.joinToString("\n")
}
__VC_END__
mkdir -p app/libs app/src/main/assets
