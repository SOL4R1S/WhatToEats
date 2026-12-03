package com.whattoeat.domain.restaurantlist.repository

import com.whattoeat.domain.restaurant.entity.MoodTag
import java.time.LocalDateTime

/**
 * List summary produced by a single projection query. The item count is computed in SQL so
 * rendering a list page does not touch the items collection (and therefore does not trigger
 * one query per list).
 */
data class RestaurantListSummary(
    val id: Long,
    val userId: Long,
    val nickname: String,
    val title: String,
    val description: String,
    val moodTag: MoodTag?,
    val itemCount: Long,
    val createdAt: LocalDateTime?,
)
