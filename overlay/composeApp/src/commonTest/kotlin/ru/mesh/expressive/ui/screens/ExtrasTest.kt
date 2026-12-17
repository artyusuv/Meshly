package ru.mesh.expressive.ui.screens

import kotlin.test.*
import kotlinx.datetime.LocalDate
import ru.mesh.expressive.util.DateUtils
import ru.mesh.expressive.data.model.*

class ExtrasTest {
    @Test fun schoolTrimesterOverridesCalendar() {
        val school = listOf(
            CorePeriodItemDTO(1,"1 триместр","2026-09-01","2026-11-13"),
            CorePeriodItemDTO(2,"Каникулы","2026-11-14","2026-11-22",true),
            CorePeriodItemDTO(3,"2 триместр","2026-11-23","2027-02-19"))
        for (mode in listOf("AUTO","TRIMESTERS")) {
            val result = DateUtils.resolveStudyPeriods(emptyList(),emptyList(),mode,"7","2026-11-23",school)
            assertEquals(2,result.size)
            assertEquals("2 триместр",result.single { it.isCurrent }.title)
        }
    }

    @Test fun leapYearAndBoundaries() {
        fun selected(date: String) = DateUtils.resolveStudyPeriods(emptyList(),emptyList(),
            "TRIMESTERS","7",date).single { it.isCurrent }
        assertEquals("1 триместр",selected("2027-11-30").title)
        assertEquals("2 триместр",selected("2027-12-01").title)
        assertEquals("2028-02-29",selected("2028-02-29").endDate)
        assertEquals("3 триместр",selected("2028-03-01").title)
    }

    @Test fun calendarsCoexist() {
        for ((mode,n) in mapOf("QUARTERS" to 4, "SEMESTERS" to 2, "TRIMESTERS" to 3)) {
            assertEquals(n,DateUtils.resolveStudyPeriods(emptyList(),emptyList(),mode,"7","2026-12-15").size)
        }
    }

    @Test fun countdownOverridesWeekdays() {
        val week = mapOf("2026-12-19" to listOf(LessonScheduleItem()),"2026-12-18" to emptyList())
        val holiday = VacationPeriodInfo("Отдых","2026-12-17","2026-12-17",1)
        assertEquals(2,learningDays(LocalDate(2026,12,16),LocalDate(2026,12,21),week,listOf(holiday)))
        assertEquals("07:00",hhmm(510-90))
    }

    @Test fun onlyFinishedVisits() {
        val entry = AttendanceDayRecord(rawDate="2026-12-14",visit=SchoolVisitRecord(timeIn="08:05",timeOut="16:41"))
        val partial = AttendanceDayRecord(rawDate="2026-12-15",visit=SchoolVisitRecord(timeIn="08:05"))
        assertEquals(516,visitMinutes(listOf(entry,entry,partial)))
    }

    @Test fun repeatedHomeworkLoads() {
        val test = ru.mesh.expressive.data.model.LessonMaterialItem(title = "Тест", url = "https://example.org/t?token=old")
        val fresh = test.copy(materialUuid = "abc", url = "https://example.org/t?token=new", isDone = true)
        val other = fresh.copy(materialUuid = "def")
        var tests = listOf(test)
        repeat(5) {
            tests = ru.mesh.expressive.data.repository.partitionTestAndFileMaterials(emptyList(), tests + fresh + other).second
            assertEquals(listOf(fresh, other), tests)
        }
    }

    @Test fun settingsAreUniqueAndPlatformSpecific() {
        val apple = featureSections(true).flatMap { it.features }
        assertEquals(Extra.entries.toSet(), apple.toSet())
        assertEquals(apple.size, apple.distinct().size)
        val android = featureSections(false).flatMap { it.features }
        assertEquals(apple.filterNot { it.group == "iPhone" || it == Extra.ALARM }, android)
        assertEquals(20, android.size)
    }

    @Test fun strictCdzResponses() {
        val tasks = (1..2).map { ru.mesh.expressive.feature.cdz.CdzTask(it.toLong(),0,it,"answer/free",
            kotlinx.serialization.json.JsonArray(emptyList()), kotlinx.serialization.json.JsonObject(emptyMap()),null) }
        fun check(s: String) = ru.mesh.expressive.feature.cdz.parseAiScriptResponse(s,tasks)
        for (invalid in listOf("", "{}", """{"answers":[{"answer":"42"}]}""",
            """{"answers":[{"task":1,"answer":" "},{"task":2,"answer":null}]}""",
            """{"answers":[{"task":1,"answer":"a"},{"task":1,"answer":"b"}]}""")) {
            assertEquals(0,check(invalid).answersByTaskId.size)
        }
        val partial = check("""{"answers":[{"task":2,"answer":"42"}]}""")
        assertEquals(setOf(2L),partial.answersByTaskId.keys)
        assertEquals(2, partial.totalInScript)
        assertEquals(true, partial.warnings.any { it.contains("1") })
    }

    @Test fun diffAndWeight() {
        assertEquals(listOf("4 → 5","+ A"),differences(mapOf("mark" to "4"),mapOf("mark" to "5","task" to "A")))
        assertEquals("4,25",listOf(MarkItem(value=4,weight=3.0),MarkItem(value=5),MarkItem(value=1,isPoint=true)).meanLabel())
        assertEquals(27,Extra.entries.size)
    }
}
