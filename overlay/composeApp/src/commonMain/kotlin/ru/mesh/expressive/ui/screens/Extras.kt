package ru.mesh.expressive.ui.screens

import androidx.compose.foundation.layout.*
import androidx.compose.foundation.selection.toggleable
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.Alignment
import androidx.compose.ui.graphics.toPixelMap
import androidx.compose.ui.graphics.toArgb
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.unit.dp
import com.russhwolf.settings.Settings
import kotlinx.datetime.*
import kotlinx.serialization.encodeToString
import kotlinx.serialization.json.Json
import ru.mesh.expressive.data.model.*
import ru.mesh.expressive.ui.components.rememberPlatformWallpaperHelper
import ru.mesh.expressive.ui.viewmodel.MeshMainViewModel

internal enum class Extra(val title: String, val group: String, val initial: Boolean = false) {
    LIVE("Урок на экране блокировки и в Dynamic Island", "iPhone"),
    WIDGETS("Виджеты · уроки, задания, оценки, баланс", "iPhone"),
    SIRI("Siri · следующий урок и задания", "iPhone"),
    RESTORE("Сохранять вход mos.ru при переустановке", "iPhone", true),
    LOCK("Блокировка Face ID или кодом", "iPhone"),
    BAG("Собрать рюкзак", "Учёба"),
    CHANGES("Изменения с прошлого просмотра", "Учёба"),
    PLAN("Планировщик домашки", "Учёба"),
    ALARM("Подъём к первому уроку", "Учёба"),
    FORECAST("Прогноз за учебный период", "Учёба", true),
    REVIEW("Повторение темы с ИИ", "Учёба"),
    CDZ("ИИ в ЦДЗ", "Учёба", true),
    EXPAND("Урок на весь экран", "Вид"),
    PROGRESS("Прогресс урока", "Вид", true),
    ICON("Альтернативная иконка", "iPhone"),
    PRIVATE("Кнопка «Скрыть экран»", "Вид"),
    WRAP("Итоги периода", "Статистика"),
    HEAT("Календарь оценок", "Статистика"),
    BEST("Лучшие дни и предметы", "Статистика"),
    HOURS("Время в школе", "Статистика"),
    MEALS("Расходы и любимые блюда", "Статистика"),
    COMPARE("Сравнение учебных периодов", "Статистика"),
    PET("Кот за выполненные задания", "Для настроения"),
    STREAK("Достижения и серии", "Для настроения"),
    DAYS("Учебные дни до каникул", "Для настроения"),
    NAMES("Названия предметов и эмодзи", "Для настроения"),
    EGG("Пасхалки", "Для настроения")
}

internal object Extras {
    private val store by lazy { Settings() }
    private val changes = mutableStateMapOf<Extra, Boolean>()
    var concealed by mutableStateOf(false)
    var account by mutableStateOf("")
    var revision by mutableStateOf(0)
    fun key(name: String) = "plus.$account.$name"
    fun read(name: String): String {
        revision
        return store.getString(key(name), "")
    }
    fun write(name: String, value: String) {
        store.putString(key(name), value)
        revision++
    }
    fun enabled(f: Extra) = changes[f] ?: store.getBoolean("plus.flag." + f.name, if (f == Extra.LIVE) store.getBoolean("plus.flag.ISLAND", false) else f.initial)
    fun set(f: Extra, on: Boolean) {
        changes[f] = on
        store.putBoolean("plus.flag." + f.name, on)
        if (f == Extra.PRIVATE && !on) concealed = false
    }
    fun subject(name: String) = if (enabled(Extra.NAMES)) read("name.$name").ifBlank { name } else name
}

interface DiaryCompanion {
    fun forgetLogin()
    fun update(payload: String)
    fun scheduleWake(iso: String)
}

internal var companionBridge: DiaryCompanion? = null
fun installDiaryCompanion(bridge: DiaryCompanion) { companionBridge = bridge }

internal data class FeatureSection(val tab: String, val title: String, val features: List<Extra>)

internal fun featureSections(apple: Boolean): List<FeatureSection> = run {
    listOf(
        FeatureSection("GENERAL", "Конфиденциальность", listOf(Extra.PRIVATE, Extra.LOCK, Extra.RESTORE)),
        FeatureSection("GENERAL", "Системные функции", listOf(Extra.WIDGETS, Extra.SIRI)),
        FeatureSection("APPEARANCE", "Оформление уроков", listOf(Extra.EXPAND, Extra.PROGRESS, Extra.ICON, Extra.NAMES)),
        FeatureSection("APPEARANCE", "Персонализация", listOf(Extra.PET, Extra.EGG)),
        FeatureSection("STUDY", "Мой день", listOf(Extra.BAG, Extra.PLAN, Extra.CHANGES, Extra.DAYS, Extra.STREAK)),
        FeatureSection("STUDY", "Успеваемость", listOf(Extra.FORECAST, Extra.WRAP, Extra.HEAT, Extra.BEST, Extra.COMPARE)),
        FeatureSection("STUDY", "Посещаемость и питание", listOf(Extra.HOURS, Extra.MEALS)),
        FeatureSection("AI", "Помощь в учёбе", listOf(Extra.CDZ, Extra.REVIEW)),
        FeatureSection("NOTIFICATIONS", "Расписание и подъём", listOf(Extra.LIVE, Extra.ALARM))
    ).map { section ->
        section.copy(features = section.features.filter { apple || (it.group != "iPhone" && it != Extra.ALARM) })
    }.filter { it.features.isNotEmpty() }
}

@Composable
internal fun FeatureRows(vm: MeshMainViewModel, section: FeatureSection) {
    Column(verticalArrangement = Arrangement.spacedBy(2.dp)) {
        SettingsSectionHeader(section.title)
        section.features.forEachIndexed { index, feature ->
            ExpressiveSegmentedCard(index, section.features.size) {
                val on = Extras.enabled(feature)
                Row(Modifier.fillMaxWidth().toggleable(on, role = Role.Switch) {
                    Extras.set(feature, it)
                }.heightIn(min = 48.dp), verticalAlignment = Alignment.CenterVertically) {
                    Text(feature.title, Modifier.weight(1f).padding(end = 8.dp))
                    Switch(checked = on, onCheckedChange = null)
                }
                val detail = when (feature) {
                    Extra.LIVE -> "Одна карточка на учебный день. На iOS 26 можно запланировать начало. Для смены урока в фоне может потребоваться открыть дневник."
                    Extra.WIDGETS -> "Нужна подпись расширения с общей группой приложения."
                    Extra.RESTORE -> "Сессия на этом iPhone хранится в Связке ключей. Выход из профиля удалит копию."
                    Extra.SIRI -> "При блокировке дневника ответы Siri отключены."
                    Extra.ALARM -> "Время подъёма настраивается в «Мой день»."
                    else -> null
                }
                if (detail != null) Text(detail, style = MaterialTheme.typography.bodySmall)
            }
        }
        if (Extra.NAMES in section.features && Extras.enabled(Extra.NAMES)) {
            val week by vm.weekSchedule.collectAsState()
            val subjects by vm.subjectSummaries.collectAsState()
            (subjects.map { it.subject } + week.values.flatten().map { it.subject }).filter { it.isNotBlank() }
                .distinct().sorted().forEach { subject ->
                    OutlinedTextField(Extras.read("name.$subject"), { Extras.write("name.$subject", it.take(50)) },
                        label = { Text(subject) }, singleLine = true, modifier = Modifier.fillMaxWidth())
                }
        }
    }
}

@Composable
internal fun wallpaperSeed(path: String?): Int? {
    val helper = rememberPlatformWallpaperHelper()
    var seed by remember(path) { mutableStateOf<Int?>(null) }
    LaunchedEffect(path) {
        if (!path.isNullOrBlank()) {
            val pixels = runCatching { helper.decodePreview(path, 48)?.toPixelMap() }.getOrNull() ?: return@LaunchedEffect
            var best = -1f
            var chosen: Int? = null
            for (x in 0 until pixels.width) for (y in 0 until pixels.height) {
                val c = pixels[x,y]
                val score = (maxOf(c.red,c.green,c.blue) - minOf(c.red,c.green,c.blue)) * c.alpha
                if (score > best) { best = score; chosen = c.toArgb() }
            }
            seed = chosen
        }
    }
    return seed
}

internal fun hhmm(minutes: Int): String {
    val m = (minutes % 1440 + 1440) % 1440
    return (m / 60).toString().padStart(2, '0') + ":" + (m % 60).toString().padStart(2, '0')
}

internal fun learningDays(today: LocalDate, until: LocalDate, schedule: Map<String,List<LessonScheduleItem>>, breaks: List<VacationPeriodInfo>): Int {
    var count = 0
    var date = today
    while (date < until) {
        val key = date.toString()
        val known = schedule[key]?.any { !it.isCanceled } ?: (date.dayOfWeek.isoDayNumber <= 5)
        if (known && breaks.none { key in it.startDate..it.endDate }) count++
        date = date.plus(1, DateTimeUnit.DAY)
    }
    return count
}

internal fun HomeworkItem.deadline() = rawTargetDate.ifBlank { rawDueDate }.take(10)
internal fun MarkItem.day() = date.take(10)
internal fun String.iso() = runCatching { LocalDate.parse(take(10)) }.getOrNull()
internal fun List<MarkItem>.meanLabel(): String {
    val valid = filter { it.value in 1..5 && it.weight > 0 && !it.isPoint }
    if (valid.isEmpty()) return "—"
    val n = kotlin.math.round(valid.sumOf { it.value * it.weight } * 100 / valid.sumOf { it.weight }).toInt()
    return (n / 100).toString() + "," + (n % 100).toString().padStart(2,'0')
}

@Composable
internal fun CompanionSync(vm: MeshMainViewModel) {
    val profile by vm.studentProfile.collectAsState()
    val tab by vm.currentTab.collectAsState()
    val active = vm.isLoggedIn && tab.name != "AUTH"
    val user = if (active) profile.contingentGuid.ifBlank { profile.id.ifBlank { profile.personId.toString() } } else "demo"
    SideEffect { Extras.account = user }
    val bridge = companionBridge ?: return
    val current by vm.scheduleToday.collectAsState()
    val next by vm.scheduleTomorrow.collectAsState()
    val tasks by vm.homeworkList.collectAsState()
    val marks by vm.recentMarks.collectAsState()
    val meals by vm.mealsBalance.collectAsState()
    val flags = Extra.entries.filter { Extras.enabled(it) && (it.group == "iPhone" || it == Extra.ALARM) }.map { it.name }
    val visible = active && !Extras.concealed
    val widgets = visible && "WIDGETS" in flags
    val siri = visible && "SIRI" in flags
    val live = visible && ("LIVE" in flags)
    val data = buildMap<String, List<String>> {
        put("flags", flags)
        if (widgets || siri || live) put("lessons", (current + next).filterNot { it.isCanceled }.map {
            listOf(it.date, it.startTime.take(5), it.endTime.take(5), Extras.subject(it.subject), it.room)
                .joinToString("|") { part -> part.replace("|"," ").take(64) }
        })
        if (widgets || siri) put("tasks", tasks.filterNot { it.isDone }.sortedBy { it.deadline() }.take(5).map { it.subject + " · " + it.description.take(80) })
        if (widgets) {
            put("marks", marks.take(4).map { it.subject + " · " + it.rawValue })
            put("balance", listOf(meals.clientBalanceRub.toString() + " ₽"))
        }
    }
    LaunchedEffect(data) { bridge.update(Json.encodeToString(data)) }
}
