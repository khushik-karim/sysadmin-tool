package local.sysadmintool.core

import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.io.BufferedReader
import java.io.InputStreamReader

/** Однократный запуск команды с ожиданием результата. */
object Shell {
    data class Result(val output: String, val status: Int)

    suspend fun run(vararg cmd: String): Result = withContext(Dispatchers.IO) {
        try {
            val p = ProcessBuilder(*cmd).redirectErrorStream(true).start()
            val out = p.inputStream.bufferedReader().readText()
            Result(out, p.waitFor())
        } catch (e: Exception) {
            Result("Ошибка запуска: ${e.message}", -1)
        }
    }
}

/** Потоковый запуск (ping): вывод приходит построчно в UI. */
class CommandRunner(private val scope: CoroutineScope) {
    var output by mutableStateOf("")
        private set
    var isRunning by mutableStateOf(false)
        private set

    private var process: Process? = null
    private var job: Job? = null

    fun run(cmd: List<String>, header: String? = null, onLine: (String) -> Unit = {}) {
        stop()
        output = header?.let { it + "\n" } ?: ""
        isRunning = true
        job = scope.launch {
            try {
                val p = withContext(Dispatchers.IO) {
                    ProcessBuilder(cmd).redirectErrorStream(true).start()
                }
                process = p
                withContext(Dispatchers.IO) {
                    BufferedReader(InputStreamReader(p.inputStream)).use { r ->
                        while (true) {
                            val line = r.readLine() ?: break
                            withContext(Dispatchers.Main) {
                                append(line + "\n")
                                onLine(line)
                            }
                        }
                    }
                    p.waitFor()
                }
            } catch (e: Exception) {
                append("Ошибка: ${e.message}\n")
            } finally {
                process = null
                isRunning = false
            }
        }
    }

    fun append(s: String) {
        output += s
        if (output.length > 200_000) output = output.takeLast(100_000)
    }

    fun setText(s: String) { output = s }

    fun stop() {
        process?.destroy()
        process = null
    }
}

object Validator {
    /** Хост/IP/домен: без пробелов и не начинается с «-». */
    fun host(raw: String): String? {
        var s = raw.trim()
        if (s.contains("://")) s = s.substringAfter("://").substringBefore("/").substringBefore(":")
        if (s.isEmpty() || s.startsWith("-") || s.length > 255) return null
        if (!s.all { it.isLetterOrDigit() || it in ".-:_%[]" }) return null
        return s.trim('[', ']')
    }

    fun isIPv4(s: String) = IPv4.parse(s) != null
    fun isIPv6(s: String) = s.contains(':') && IPv6.parse(s) != null
}

fun Double.fmt(d: Int = 1) = String.format(java.util.Locale.US, "%.${d}f", this)
