package ru.mesh.expressive.data.repository

import ru.mesh.expressive.data.model.*
import ru.mesh.expressive.data.remote.OrderItemDTO

internal fun OrderItemDTO.receiptTitle(): String = items.flatMap { item ->
    val parts = item.complex?.complexItems.orEmpty().mapNotNull { part ->
        part.name?.trim()?.takeIf { it.isNotEmpty() }?.let { name ->
            if ((part.amount ?: 0) > 1) name + " × " + part.amount else name
        }
    }
    parts.ifEmpty {
        listOf(item.dish?.name?.takeIf { it.isNotBlank() }
            ?: item.complex?.name?.takeIf { it.isNotBlank() } ?: "Позиция без названия")
    }
}.joinToString("\n").ifBlank { "Буфет / Комплекс" }

internal fun receiptDate(raw: String): String =
    runCatching { kotlinx.datetime.LocalDate.parse(raw.take(10)) }
        .getOrNull()?.let { raw.substring(8, 10) + "." + raw.substring(5, 7) } ?: raw

// Apply the same rules to cached data from older app versions.
internal fun AttendanceSummary.currentPlans(today: String): AttendanceSummary {
    val upcoming = plannedAbsences.filter { it.date >= today }.distinctBy { it.date }.sortedBy { it.date }
    return copy(plannedAbsences = upcoming, plannedAbsencesCount = upcoming.size,
        days = days.map { day ->
            if (day.rawDate >= today) day else day.copy(plannedAbsence = null,
                missedLessons = day.missedLessons.map { it.copy(isPlanned = false) })
        })
}

internal fun FeedEventItem.matchLesson(schedule: Map<String, List<LessonScheduleItem>>): LessonScheduleItem? {
    val lessons = schedule.values.flatten()
    lessonId?.let { id ->
        return lessons.firstOrNull { it.id.removePrefix("ev_").substringBefore("_") == id.toString() }
    }
    markId?.let { id ->
        lessons.firstOrNull { it.markId?.toString() == id || it.marks.any { m -> m.id == id } }?.let { return it }
    }
    val date = lessonDate ?: preparedForDate ?: datetime.take(10)
    val candidates = schedule[date].orEmpty().filter { it.subject.equals(subjectName, true) }
    if (markId != null) return null
    if (markValue != null) {
        return candidates.singleOrNull { lesson ->
            lesson.rawMark == markValue || lesson.mark?.toString() == markValue ||
                lesson.marks.any { it.rawValue == markValue }
        }
    }
    return candidates.singleOrNull()
}
