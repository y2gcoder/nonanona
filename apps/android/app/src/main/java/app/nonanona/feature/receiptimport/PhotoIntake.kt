package app.nonanona.feature.receiptimport

import android.content.ContentResolver
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.webkit.MimeTypeMap
import java.io.IOException
import java.io.InputStream

// 공유 메뉴(ACTION_SEND, ACTION_SEND_MULTIPLE)로 받은 URI를 꺼낸다. 사진과 PDF를 함께 보내면 인텐트 형식이 모든 형식("*/*")으로
// 오므로 여기서는 형식을 보지 않고, 파일마다 incomingFile이 실제 형식으로 나눈다.
fun Intent.sharedFileUris(): List<Uri> =
    when (action) {
        Intent.ACTION_SEND -> listOfNotNull(streamExtra())
        Intent.ACTION_SEND_MULTIPLE -> streamListExtra()
        else -> emptyList()
    }

private fun Intent.streamExtra(): Uri? =
    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
        getParcelableExtra(Intent.EXTRA_STREAM, Uri::class.java)
    } else {
        @Suppress("DEPRECATION")
        getParcelableExtra(Intent.EXTRA_STREAM)
    }

private fun Intent.streamListExtra(): List<Uri> =
    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
        getParcelableArrayListExtra(Intent.EXTRA_STREAM, Uri::class.java).orEmpty()
    } else {
        @Suppress("DEPRECATION")
        getParcelableArrayListExtra<Uri>(Intent.EXTRA_STREAM).orEmpty()
    }

fun ContentResolver.incomingPhoto(uri: Uri): IncomingPhoto {
    val extension = mimeType(uri)?.let { MimeTypeMap.getSingleton().getExtensionFromMimeType(it) } ?: "img"
    return IncomingPhoto(extension) { openShared(uri) }
}

/** 읽기 권한을 잃은 URI도 입출력 오류로 바꿔, 가져오기가 예외로 끝나지 않고 실패로 알려지게 한다. */
internal fun ContentResolver.openShared(uri: Uri): InputStream =
    try {
        openInputStream(uri)
    } catch (e: SecurityException) {
        throw IOException("lost access to shared file", e)
    } ?: throw IOException("cannot open shared file")

/** 받은 파일의 실제 형식. 제공자가 알려 주지 않으면 이름의 확장자로 짐작한다. */
internal fun ContentResolver.mimeType(uri: Uri): String? =
    runCatching { getType(uri) }.getOrNull()
        ?: MimeTypeMap.getFileExtensionFromUrl(uri.toString()).takeIf { it.isNotEmpty() }?.let {
            MimeTypeMap.getSingleton().getMimeTypeFromExtension(it.lowercase())
        }
