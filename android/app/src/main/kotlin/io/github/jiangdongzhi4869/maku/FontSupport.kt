package io.github.jiangdongzhi4869.maku

import android.content.Context
import android.net.Uri
import java.io.File
import java.nio.ByteBuffer
import java.nio.ByteOrder

/** Imports a user-selected subtitle font into app storage and reads its family name. */
object FontSupport {

    fun copyAndReadFamily(context: Context, uri: Uri, displayName: String): Map<String, String> {
        val fontsDir = File(context.filesDir, "fonts").apply { mkdirs() }
        val lower = displayName.lowercase()
        val ext = when {
            lower.endsWith(".otf") -> "otf"
            lower.endsWith(".ttf") -> "ttf"
            else -> throw IllegalArgumentException("仅支持 .ttf / .otf 字体文件")
        }
        val tmp = File(fontsDir, "custom_import.tmp")
        val maxBytes = 64L * 1024 * 1024
        try {
            context.contentResolver.openInputStream(uri)?.use { input ->
                tmp.outputStream().use { output ->
                    val buf = ByteArray(64 * 1024)
                    var total = 0L
                    while (true) {
                        val n = input.read(buf)
                        if (n < 0) break
                        total += n
                        if (total > maxBytes) {
                            throw IllegalArgumentException("字体文件过大（最大 64 MB）")
                        }
                        output.write(buf, 0, n)
                    }
                }
            } ?: throw IllegalStateException("无法读取字体文件")
        } catch (e: Exception) {
            tmp.delete()
            throw e
        }
        val family = try {
            readFamilyName(tmp)
        } catch (_: Exception) {
            tmp.delete()
            throw IllegalArgumentException("无法解析字体文件，请选择有效的 TTF/OTF 字体")
        }
        if (family.isBlank()) {
            tmp.delete()
            throw IllegalArgumentException("字体文件中未找到字体名称")
        }
        val out = File(fontsDir, "custom_font.$ext")
        fontsDir.listFiles()?.forEach { f ->
            if ((f.name.startsWith("custom_font.") || f.name == "custom_import.tmp") && f != tmp) {
                f.delete()
            }
        }
        if (out.exists()) out.delete()
        if (!tmp.renameTo(out)) {
            tmp.copyTo(out, overwrite = true)
            tmp.delete()
        }
        return mapOf(
            "path" to out.absolutePath,
            "family" to family,
            "name" to displayName,
        )
    }

    /** Reads the font family name from the SFNT `name` table (nameID 1/16). */
    private fun readFamilyName(file: File): String {
        val bytes = file.readBytes()
        if (bytes.size < 12) return ""
        val buf = ByteBuffer.wrap(bytes).order(ByteOrder.BIG_ENDIAN)
        val tag = buf.getInt(0)
        // TTF/OTF: 0x00010000, 'OTTO', 'true', 'typ1' (all start at 0).
        if (tag != 0x00010000 && tag != 0x4F54544F && tag != 0x74727565 && tag != 0x74797031) {
            return ""
        }
        val numTables = buf.getShort(4).toInt() and 0xFFFF
        var nameOffset = -1
        var p = 12
        for (i in 0 until numTables) {
            if (p + 16 > bytes.size) break
            if (buf.getInt(p) == 0x6E616D65) { // 'name'
                nameOffset = buf.getInt(p + 8)
                break
            }
            p += 16
        }
        if (nameOffset < 0 || nameOffset + 6 > bytes.size) return ""
        val count = buf.getShort(nameOffset + 2).toInt() and 0xFFFF
        val stringOffset = nameOffset + (buf.getShort(nameOffset + 4).toInt() and 0xFFFF)
        var best: String? = null
        var bestScore = -1
        for (i in 0 until count) {
            val rec = nameOffset + 6 + i * 12
            if (rec + 12 > bytes.size) break
            val platform = buf.getShort(rec).toInt() and 0xFFFF
            val encoding = buf.getShort(rec + 2).toInt() and 0xFFFF
            val language = buf.getShort(rec + 4).toInt() and 0xFFFF
            val nameId = buf.getShort(rec + 6).toInt() and 0xFFFF
            if (nameId != 1 && nameId != 16) continue
            val len = buf.getShort(rec + 8).toInt() and 0xFFFF
            val off = buf.getShort(rec + 10).toInt() and 0xFFFF
            val start = stringOffset + off
            if (start < 0 || start + len > bytes.size || len <= 0) continue
            val raw = bytes.copyOfRange(start, start + len)
            val text = when {
                platform == 3 || platform == 0 -> String(raw, Charsets.UTF_16BE)
                platform == 1 && encoding == 0 -> String(raw, Charsets.ISO_8859_1)
                else -> continue
            }.trim { it <= ' ' || it == '\u0000' }
            if (text.isEmpty()) continue
            var score = 0
            if (platform == 3) score += 10
            if (language == 0x0409) score += 5
            score += if (nameId == 16) 3 else 1
            if (score > bestScore) {
                bestScore = score
                best = text
            }
        }
        return best ?: ""
    }
}
