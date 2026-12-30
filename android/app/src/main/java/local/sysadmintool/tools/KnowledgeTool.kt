package local.sysadmintool.tools

import android.app.Application
import android.graphics.BitmapFactory
import androidx.activity.compose.BackHandler
import androidx.compose.foundation.Image
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyListState
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.relocation.BringIntoViewRequester
import androidx.compose.foundation.relocation.bringIntoViewRequester
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material.icons.filled.Close
import androidx.compose.material.icons.filled.Lightbulb
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.FilterQuality
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import local.sysadmintool.core.Knowledge
import local.sysadmintool.core.RTone
import local.sysadmintool.core.Report
import local.sysadmintool.core.cell
import local.sysadmintool.core.openUri
import local.sysadmintool.ui.Orange

class KnowledgeState(private val app: Application) {
    val base by lazy { Knowledge.get(app) }
    var query by mutableStateOf("")
    var open by mutableStateOf<Knowledge.Article?>(null)

    fun report(): Report {
        val a = open ?: return Report()
        return Report(a.title).apply {
            text(a.summary)
            a.blocks.forEach { b ->
                b.pic?.let { p -> Knowledge.picture(app, p, false)?.let { image(it, b.alt) } }
                b.h?.let { heading(it) }
                b.text?.let { text(it) }
                b.note?.let { notes(listOf(RTone.WARN to it)) }
                notes(b.list.map { RTone.MUTED to it })
                table(b.head, b.rows.map { r -> r.map { cell(it) } })
            }
            text("Источники: " + a.refs.joinToString(", "))
        }
    }
}

/** База знаний: справочник по стандартам сети, работает без интернета. */
@Composable
fun KnowledgeScreen(s: KnowledgeState) {
    // У найденного и у полного списка своё место прокрутки; оно сохраняется, пока открыта статья.
    val list = rememberLazyListState()
    val found = remember(s.query) { LazyListState() }
    val a = s.open
    if (a != null) {
        BackHandler { s.open = null }
        key(a.id) { ArticlePage(s, a) }
        return
    }
    val muted = MaterialTheme.colorScheme.onSurfaceVariant
    val searching = Knowledge.words(s.query).isNotEmpty()
    val hits = remember(s.query) { s.base.find(s.query) }
    Column(Modifier.fillMaxSize()) {
        OutlinedTextField(
            s.query, { s.query = it }, Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 8.dp), singleLine = true,
            label = { Text("Поиск: 3389, dfs, 568b, mtu…") },
            trailingIcon = if (s.query.isNotEmpty()) ({ IconButton({ s.query = "" }) { Icon(Icons.Filled.Close, "Очистить") } }) else null,
        )
        key(searching) { LazyColumn(Modifier.fillMaxSize(), state = if (searching) found else list, contentPadding = PaddingValues(bottom = 16.dp)) {
            if (searching) {
                if (hits.isEmpty()) item { Text("Ничего не найдено. Попробуйте одно слово или номер: vlan, 443, poe.", Modifier.padding(16.dp), color = muted) }
                items(hits, key = { it.article.id }) { h -> Item(h.article.title, h.place) { s.open = h.article } }
            } else s.base.sections.forEach { sec ->
                item(key = sec.title) { Text(sec.title, Modifier.padding(start = 16.dp, top = 16.dp, bottom = 4.dp), color = MaterialTheme.colorScheme.primary, style = MaterialTheme.typography.titleSmall) }
                items(sec.articles, key = { it.id }) { x -> Item(x.title, x.summary) { s.open = x } }
            }
        } }
    }
}

@Composable
private fun Item(title: String, sub: String, open: () -> Unit) {
    Column(Modifier.fillMaxWidth().clickable(onClick = open).padding(horizontal = 16.dp, vertical = 10.dp)) {
        Text(title)
        Text(sub, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant, maxLines = 2, overflow = TextOverflow.Ellipsis)
    }
}

@OptIn(ExperimentalLayoutApi::class, ExperimentalFoundationApi::class)
@Composable
private fun ArticlePage(s: KnowledgeState, a: Knowledge.Article) {
    val ctx = LocalContext.current
    val muted = MaterialTheme.colorScheme.onSurfaceVariant
    val small = MaterialTheme.typography.bodySmall
    val words = remember(s.query) { Knowledge.words(s.query) }
    val target = remember { BringIntoViewRequester() }
    fun found(r: List<String>) = words.isNotEmpty() && Knowledge.has(r.joinToString(" · "), words)
    val first = remember { a.blocks.firstNotNullOfOrNull { b -> b.rows.firstOrNull { found(it) } } }
    LaunchedEffect(Unit) { if (first != null) { kotlinx.coroutines.delay(200); target.bringIntoView() } }
    Column(Modifier.fillMaxSize()) {
        Row(Modifier.padding(horizontal = 4.dp), verticalAlignment = Alignment.CenterVertically) {
            IconButton({ s.open = null }) { Icon(Icons.AutoMirrored.Filled.ArrowBack, "К списку статей") }
            Text(a.title, Modifier.weight(1f).padding(end = 12.dp), style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.SemiBold)
        }
        SelectionContainer {
            Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(16.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
                Text(a.summary, color = muted)
                a.blocks.forEach { b ->
                    b.pic?.let { p ->
                        val bmp = remember(p) { Knowledge.picture(ctx, p, true)?.let { BitmapFactory.decodeByteArray(it, 0, it.size)?.asImageBitmap() } }
                        if (bmp != null) Image(bmp, b.alt, Modifier.widthIn(max = 560.dp).fillMaxWidth().clip(RoundedCornerShape(10.dp)), contentScale = ContentScale.FillWidth, filterQuality = FilterQuality.High)
                    }
                    b.h?.let { Text(it, style = MaterialTheme.typography.titleMedium) }
                    b.text?.let { Text(it) }
                    b.note?.let {
                        Row(Modifier.fillMaxWidth().clip(RoundedCornerShape(10.dp)).background(Orange.copy(alpha = 0.13f)).padding(10.dp), horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                            Icon(Icons.Filled.Lightbulb, "Важно", Modifier.size(20.dp), tint = Orange)
                            Text(it, Modifier.weight(1f))
                        }
                    }
                    if (b.list.isNotEmpty()) Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
                        b.list.forEach { Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) { Text("•", color = muted); Text(it, Modifier.weight(1f)) } }
                    }
                    if (b.head.isNotEmpty()) BoxWithConstraints(Modifier.fillMaxWidth().clip(RoundedCornerShape(10.dp)).background(MaterialTheme.colorScheme.surfaceContainer)) {
                        val scale = LocalDensity.current.fontScale
                        val w = remember(maxWidth, scale) { Knowledge.widths(b, maxWidth.value, 7.5f * scale, 22) }
                        Column(Modifier.horizontalScroll(rememberScrollState())) {
                            Line(b.head, w, muted, Modifier, true)
                            b.rows.forEach { r ->
                                HorizontalDivider(Modifier.width(w.sum().dp))
                                val m = if (found(r)) Modifier.background(MaterialTheme.colorScheme.primary.copy(alpha = 0.3f)) else Modifier
                                Line(r, w, Color.Unspecified, if (r === first) m.bringIntoViewRequester(target) else m, false)
                            }
                        }
                    }
                }
                FlowRow(horizontalArrangement = Arrangement.spacedBy(10.dp), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                    Text("Источники:", style = small, color = muted)
                    a.refs.forEach { r ->
                        val link = Knowledge.link(r)
                        if (link == null) Text(r, style = small, color = muted)
                        else Text(r, Modifier.clickable { openUri(ctx, link) }.padding(vertical = 2.dp), style = small, color = MaterialTheme.colorScheme.primary)
                    }
                }
            }
        }
    }
}

@Composable
private fun Line(cells: List<String>, w: List<Float>, color: Color, modifier: Modifier, head: Boolean) {
    Row(modifier) {
        cells.forEachIndexed { i, c ->
            Text(c, Modifier.width(w[i].dp).padding(horizontal = 8.dp, vertical = 6.dp), color = color, style = MaterialTheme.typography.bodyMedium, fontWeight = if (head) FontWeight.SemiBold else null)
        }
    }
}
