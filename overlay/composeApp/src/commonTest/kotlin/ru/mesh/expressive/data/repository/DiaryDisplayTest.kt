package ru.mesh.expressive.data.repository

import kotlin.test.*
import ru.mesh.expressive.data.model.*
import ru.mesh.expressive.data.remote.*
import ru.mesh.expressive.ui.screens.lessonMinute

class DiaryDisplayTest {
    @Test fun wholeReceipt() {
        val meal = OrderItemDTO(items = listOf(
            OrderSubItemDTO(dish = DishDTO(name = "Сок")),
            OrderSubItemDTO(complex = ComplexDTO(complexItems = listOf(
                ComplexItemDTO(name = "Рис"), ComplexItemDTO(name = "Хлеб", amount = 2)
            ))),
            OrderSubItemDTO(dish = DishDTO(name = "Сок"))
        ))
        assertEquals("Сок\nРис\nХлеб × 2\nСок", meal.receiptTitle())
        assertEquals("14.12", receiptDate("2026-12-14T12:15:00"))
        assertEquals("", receiptDate(""))
    }

    @Test fun expiredPlansStayInHistory() {
        val old = PlannedAbsenceItem(date = "2026-09-10")
        val today = PlannedAbsenceItem(date = "2026-12-15")
        val summary = AttendanceSummary(plannedAbsences = listOf(old, today, today),
            days = listOf(AttendanceDayRecord(rawDate = old.date, plannedAbsence = old,
                missedLessons = listOf(MissedLessonItem(isPlanned = true)))))
        val result = summary.currentPlans(today.date)
        assertEquals(listOf(today), result.plannedAbsences)
        assertEquals(1, result.plannedAbsencesCount)
        assertNull(result.days.single().plannedAbsence)
        assertFalse(result.days.single().missedLessons.single().isPlanned)
    }

    @Test fun feedPrefersIdsOverPublicationDate() {
        val first = LessonScheduleItem(id = "ev_10", subject = "Физика", markId = 51, mark = 5)
        val second = first.copy(id = "ev_11", markId = 52)
        val day = "2026-12-14"
        val schedule = mapOf(day to listOf(first, second))
        val event = FeedEventItem(subjectName = "Физика", datetime = "2026-12-15", markValue = "5")
        assertEquals(second, event.copy(lessonId = 11).matchLesson(schedule))
        assertEquals(first, event.copy(markId = "51").matchLesson(schedule))
        assertNull(event.copy(lessonDate = day).matchLesson(schedule))
        assertNull(event.copy(lessonDate = day, markId = "99").matchLesson(schedule))
    }

    @Test fun bellClock() {
        assertEquals(485, lessonMinute("08:05"))
        assertEquals(615, lessonMinute("10:15:00"))
        assertNull(lessonMinute("24:67"))
        assertNull(lessonMinute(""))
    }
}
