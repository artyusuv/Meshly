package ru.mesh.expressive.ui.screens

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalClipboardManager
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.unit.dp
import kotlinx.coroutines.launch
import kotlinx.datetime.*
import kotlinx.serialization.encodeToString
import kotlinx.serialization.json.Json
import ru.mesh.expressive.data.ai.AiEndpointStore
import ru.mesh.expressive.data.model.*
import ru.mesh.expressive.data.repository.AiRepository
import ru.mesh.expressive.ui.components.PlatformModalBottomSheet
import ru.mesh.expressive.ui.viewmodel.MeshMainViewModel
import ru.mesh.expressive.util.DateUtils

internal fun differences(previous: Map<String,String>, current: Map<String,String>): List<String> =
    (previous.keys + current.keys).mapNotNull { key ->
        when {
            previous[key] == current[key] -> null
            key !in previous -> "+ " + current[key]
            key !in current -> "Убрано из списка · " + previous[key]
            else -> previous[key] + " → " + current[key]
        }
    }

internal fun visitMinutes(days: List<AttendanceDayRecord>): Int = days.distinctBy { it.rawDate }.sumOf {
    val start = lessonMinute(it.visit?.timeIn.orEmpty())
    val end = lessonMinute(it.visit?.timeOut.orEmpty())
    if (start != null && end != null && end > start) end - start else 0
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
internal fun DiaryTools(vm: MeshMainViewModel) {
    var open by remember { mutableStateOf(false) }
    Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
        FilledTonalButton(onClick = { open = true }, modifier = Modifier.weight(1f)) { Text("Мой день") }
        if (Extras.enabled(Extra.PRIVATE)) OutlinedButton(onClick = { Extras.concealed = true }) { Text("Скрыть экран") }
    }
    if (open) PlatformModalBottomSheet(onDismissRequest = { open = false },
        sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true)) {
        Column(Modifier.fillMaxWidth().verticalScroll(rememberScrollState()).padding(horizontal = 16.dp)
            .navigationBarsPadding().padding(bottom = 24.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Text("Мой день", Modifier.weight(1f), style = MaterialTheme.typography.headlineSmall)
            }
            key(Extras.account) { ToolCards(vm) }
        }
    }
}

@Composable
private fun ToolCard(feature: Extra, content: @Composable ColumnScope.() -> Unit) {
    Card(modifier = Modifier.fillMaxWidth(), shape = RoundedCornerShape(24.dp)) {
        Column(Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            Text(feature.title, style = MaterialTheme.typography.titleMedium, color = MaterialTheme.colorScheme.primary)
            content()
        }
    }
}

@Composable
private fun ToolCards(vm: MeshMainViewModel) {
    val today = Clock.System.todayIn(TimeZone.currentSystemDefault())
    val tomorrow = today.plus(1, DateTimeUnit.DAY)
    val todayList by vm.scheduleToday.collectAsState()
    val tomorrowList by vm.scheduleTomorrow.collectAsState()
    val week by vm.weekSchedule.collectAsState()
    val tasks by vm.homeworkList.collectAsState()
    val meals by vm.mealsBalance.collectAsState()
    val attendance by vm.attendance.collectAsState()
    val vacations by vm.vacationPeriods.collectAsState()
    val subjects by vm.subjectSummaries.collectAsState()
    val periods by vm.periodsSchedules.collectAsState()
    val core by vm.corePeriods.collectAsState()
    val mode by vm.studyPeriodMode.collectAsState()
    val profile by vm.studentProfile.collectAsState()
    val options = remember(periods, subjects, core, mode, profile.className, today) {
        DateUtils.resolveStudyPeriods(periods, subjects, mode, profile.className, today.toString(), core)
    }
    val current = options.firstOrNull { it.isCurrent }
    val marks = subjects.flatMap { it.marks }.filter { it.value in 1..5 && !it.isPoint && it.day().iso() != null }
    fun inPeriod(p: StudyPeriodOption?) = marks.filter { p != null && it.day() in p.startDate..p.endDate }
    val recent = inPeriod(current)
    val upcoming = tomorrowList.filterNot { it.isCanceled }.sortedBy { it.startTime }
    val done = tasks.filter { it.isDone }
    val enabled = Extra.entries.filter { (it != Extra.ALARM || companionBridge != null) && Extras.enabled(it) && it !in listOf(Extra.CDZ,Extra.FORECAST,Extra.NAMES) && it.group !in listOf("Вид","iPhone") }
    Text(current?.let { it.title + " · " + it.startDate + " — " + it.endDate } ?: "Период не определён")
    Text("Расчёты по загруженным данным", style = MaterialTheme.typography.labelSmall)
    if (enabled.isEmpty()) Text("Инструменты и статистика включаются в настройках учёбы.")
    enabled.forEach { f ->
        key(f) {
            ToolCard(f) {
                when (f) {
                    Extra.BAG -> {
                        val pack = upcoming.map { l ->
                            when {
                                l.subject.contains("физическ", true) -> "Спортивная форма"
                                l.subject.contains("геометр", true) -> "Геометрия · линейка и циркуль"
                                else -> Extras.subject(l.subject) + " · тетрадь и учебник"
                            }
                        }.distinct()
                        if (pack.isEmpty()) Text("На завтра нет уроков в расписании.")
                        pack.forEach { name ->
                            val id = "bag.$tomorrow.$name"
                            val checked = Extras.read(id) == "1"
                            Row(Modifier.fillMaxWidth().clickable { Extras.write(id, if (checked) "" else "1") },
                                verticalAlignment = Alignment.CenterVertically) {
                                Checkbox(checked, null)
                                Text(name, Modifier.padding(10.dp))
                            }
                        }
                    }
                    Extra.CHANGES -> {
                        val snapshot = buildMap<String,String> {
                            (todayList + tomorrowList).forEach {
                                put("L" + it.date + it.lessonNumber, it.date + " · " + it.startTime + " " + it.subject + " " + it.room + if (it.isCanceled) " · отменён" else "")
                            }
                            tasks.forEach { put("H" + it.id, it.subject + " · " + it.deadline() + " " + it.description.take(160)) }
                            recent.forEach { put("M" + it.id, it.subject + " · " + it.day() + " · " + it.rawValue) }
                        }
                        val old = Extras.read("snapshot")
                        val previous = runCatching { Json.decodeFromString<Map<String,String>>(old) }.getOrNull()
                        val changed = if (previous == null) emptyList() else differences(previous, snapshot)
                        if (previous == null) Text("Запомни расписание, оценки и задания для первого сравнения.")
                        else if (changed.isEmpty()) Text("Ничего не изменилось")
                        else changed.forEach { Text(it) }
                        if (snapshot.isNotEmpty()) TextButton(onClick = { Extras.write("snapshot", Json.encodeToString(snapshot)) }) {
                            Text(if (previous == null) "Запомнить" else "Отметить просмотренным")
                        }
                    }
                    Extra.PLAN -> {
                        var start by remember { mutableStateOf(17*60) }
                        var minutes by remember { mutableStateOf(90) }
                        Text("Начало " + hhmm(start) + " · свободно " + minutes + " мин")
                        Slider(start.toFloat(), { start = it.toInt() }, valueRange = 720f..1200f, steps = 31)
                        Slider(minutes.toFloat(), { minutes = it.toInt() }, valueRange = 30f..210f, steps = 5)
                        val pending = tasks.filterNot { it.isDone }.sortedBy { it.deadline().ifBlank { "9999" } }
                        if (pending.isEmpty()) Text("Заданий нет")
                        pending.take(minutes / 30).forEachIndexed { i, task ->
                            Text(hhmm(start + 30*i) + "–" + hhmm(start + 30*i + 25) + " · " + task.subject,
                                Modifier.fillMaxWidth().clickable { vm.openHomeworkDetails(task) }.padding(vertical = 6.dp))
                        }
                        if (pending.size > minutes/30) Text("За пределами плана · " + (pending.size - minutes/30))
                    }
                    Extra.ALARM -> {
                        val first = upcoming.firstOrNull()
                        val minute = lessonMinute(first?.startTime.orEmpty())
                        if (minute == null) Text("На завтра нет времени первого урока.")
                        else {
                            var lead by remember { mutableStateOf(90) }
                            val time = hhmm(minute - lead)
                            Text("Завтра в " + time + " · за " + lead + " мин до урока")
                            Slider(lead.toFloat(), { lead = it.toInt() }, valueRange = 15f..180f, steps = 10)
                            if (companionBridge != null) Button(onClick = { companionBridge?.scheduleWake(tomorrow.toString() + "T" + time) }) {
                                Text("Поставить на завтра")
                            }
                        }
                    }
                    Extra.REVIEW -> Review(vm, (todayList + upcoming).filterNot { it.isCanceled })
                    Extra.WRAP -> {
                        Text("Оценок · " + recent.size + "     Пятёрок · " + recent.count { it.value == 5 })
                        Text("Средневзвешенный балл · " + recent.meanLabel())
                    }
                    Extra.HEAT -> {
                        val byDate = recent.groupBy { it.day() }
                        val start = current?.startDate?.iso()
                        val end = current?.endDate?.iso()
                        if (start == null || end == null) Text("Нет дат периода")
                        else {
                            Text("Пн — Вс · средний балл за день")
                            var monday = start.minus(start.dayOfWeek.isoDayNumber-1, DateTimeUnit.DAY)
                            while (monday <= end) {
                                Row(horizontalArrangement = Arrangement.spacedBy(3.dp)) {
                                    repeat(7) { i ->
                                        val date = monday.plus(i,DateTimeUnit.DAY)
                                        val list = byDate[date.toString()].orEmpty()
                                        val value = list.meanLabel().replace(',', '.').toDoubleOrNull() ?: 0.0
                                        val tint = when {
                                            value >= 4.5 -> MaterialTheme.colorScheme.primaryContainer
                                            value >= 3.5 -> MaterialTheme.colorScheme.tertiaryContainer
                                            list.isNotEmpty() -> MaterialTheme.colorScheme.errorContainer
                                            else -> MaterialTheme.colorScheme.surface
                                        }
                                        Box(Modifier.weight(1f).height(42.dp).background(tint,RoundedCornerShape(9.dp)),contentAlignment = Alignment.Center) {
                                            if (date in start..end) Text(date.dayOfMonth.toString() + if (list.isEmpty()) "" else "\n" + list.meanLabel().take(3), style = MaterialTheme.typography.labelSmall)
                                        }
                                    }
                                }
                                monday = monday.plus(7,DateTimeUnit.DAY)
                            }
                        }
                    }
                    Extra.BEST -> {
                        val days = listOf("Пн","Вт","Ср","Чт","Пт","Сб","Вс")
                        fun best(group: Map<String,List<MarkItem>>) = group.maxByOrNull { it.value.map { m -> m.value }.average() }
                            ?.let { it.key + " · " + it.value.size + " оценок" } ?: "—"
                        Text(best(recent.groupBy { days[it.day().iso()!!.dayOfWeek.isoDayNumber-1] }))
                        Text(best(recent.groupBy { it.subject }))
                    }
                    Extra.HOURS -> {
                        val year = DateUtils.getAcademicStartYear(today)
                        val minutes = visitMinutes(attendance.days.filter { it.rawDate in "$year-09-01"..today.toString() })
                        Text("По загруженным входам и выходам · " + minutes/60 + " ч " + minutes%60 + " мин")
                    }
                    Extra.MEALS -> {
                        val payments = meals.transactions.filter { it.isDebit && !it.isPreferential }
                        Text("По загруженным чекам · " + kotlin.math.round(payments.sumOf { it.amountRub } * 100)/100 + " ₽")
                        payments.flatMap { it.title.lines() }.groupingBy { it }.eachCount().entries.sortedByDescending { it.value }.take(3).forEach {
                            Text(it.key + " · " + it.value + " раз")
                        }
                    }
                    Extra.COMPARE -> options.forEach { period -> Text(period.title + " · " + inPeriod(period).meanLabel()) }
                    Extra.PET -> Text(when (done.size) {
                        0 -> "🐾 Котёнок ждёт первое задание"
                        in 1..4 -> "🐱 Котёнок · до роста ещё " + (5-done.size)
                        in 5..14 -> "😸 Кот-ученик · до роста ещё " + (15-done.size)
                        else -> "😼 Кот-профессор"
                    })
                    Extra.STREAK -> {
                        val dates = done.mapNotNull { it.deadline().iso() }.distinct().sorted()
                        var best = 0
                        var run = 0
                        dates.forEachIndexed { i, date ->
                            run = if (i > 0 && dates[i-1].daysUntil(date) == 1) run + 1 else 1
                            best = maxOf(run, best)
                        }
                        Text("Выполнено · " + done.size + "    Лучшая серия по датам сдачи · " + best)
                        if (done.size >= 5) Text("🏅 Пять заданий позади")
                    }
                    Extra.DAYS -> {
                        val vacation = vacations.filter { it.startDate > today.toString() }.minByOrNull { it.startDate }
                        val date = vacation?.startDate?.iso()
                        if (date == null) Text("Школа пока не указала каникулы")
                        else Text("Примерно " + learningDays(today,date,week,vacations) + " · до " + date + ". Для неизвестных дней считаем пятидневку.")
                    }
                    Extra.EGG -> {
                        var taps by remember { mutableStateOf(0) }
                        TextButton(onClick = { taps++ }) { Text(if (taps % 5 == 4) "🐈 Кот съел домашку. Свидетелей нет." else "Заглянуть под парту · " + taps) }
                    }
                    else -> Unit
                }
            }
        }
    }
}

@Composable
private fun Review(vm: MeshMainViewModel, lessons: List<LessonScheduleItem>) {
    val prompts = lessons.map { it.subject + " · " + it.topic.orEmpty() }.distinct()
    var topic by remember { mutableStateOf(prompts.firstOrNull().orEmpty()) }
    var answer by remember { mutableStateOf("") }
    var working by remember { mutableStateOf(false) }
    val scope = rememberCoroutineScope()
    val clipboard = LocalClipboardManager.current
    val endpoint = activeAi(AiEndpointStore(vm.sessionManager))
    val request = "Объясни тему простыми словами, дай пример и три вопроса для самопроверки. Тема — " + topic
    prompts.forEach { name -> TextButton(onClick = { topic = name; answer = "" }, enabled = !working) { Text(name) } }
    OutlinedTextField(topic, { topic = it; answer = "" }, enabled = !working, label = { Text("Тема") })
    TextButton(onClick = { clipboard.setText(AnnotatedString(request)) }) { Text("Скопировать запрос") }
    if (endpoint != null) {
        Button(enabled = !working && topic.isNotBlank(), onClick = {
            working = true
            scope.launch {
                try {
                    answer = reviewClient.complete(endpoint,request,"Ты репетитор. Объясняй на русском.").getOrElse { "Не удалось получить ответ. Проверь подключение ИИ." }
                } finally { working = false }
            }
        }) { Text(if (working) "Подготовка…" else "Отправить тему · " + endpoint.name.ifBlank { endpoint.baseUrl }) }
    } else Text("Подключить провайдера можно в настройках ИИ.")
    if (answer.isNotBlank()) Text(answer)
}
private val reviewClient by lazy { AiRepository() }
