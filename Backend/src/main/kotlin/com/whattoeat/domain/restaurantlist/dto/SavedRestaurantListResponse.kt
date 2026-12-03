package com.whattoeat.domain.restaurantlist.dto

import com.whattoeat.domain.restaurant.entity.MoodTag
import com.whattoeat.domain.restaurantlist.entity.SavedRestaurantList
import com.whattoeat.domain.restaurantlist.entity.RestaurantList

import java.time.LocalDateTime

data class SavedRestaurantListResponse(
    val listId: Long?,
    val userId: Long?,
    val nickname: String,
    val title: String,
    val description: String,
    val moodTag: MoodTag?,
    val items: List<RestaurantListResponse.RestaurantListItemDetail>,
    val savedAt: LocalDateTime?
) {
    companion object {
        @JvmStatic
        fun from(
            savedRestaurantList: SavedRestaurantList
        ): SavedRestaurantListResponse {
            val restaurantList = savedRestaurantList.restaurantList

            return from(restaurantList, savedRestaurantList.createdAt)
        }

        /**
         * 저장 시각과 미리 로딩한 리스트 그래프로 응답을 만든다.
         * 목록 조회에서 리스트별 items/user 지연 로딩(N+1)을 피하기 위해 사용한다.
         */
        @JvmStatic
        fun from(
            restaurantList: RestaurantList,
            savedAt: LocalDateTime?
        ): SavedRestaurantListResponse {

            return SavedRestaurantListResponse(
                restaurantList.id,
                restaurantList.user.id,
                restaurantList.user.nickname,
                restaurantList.title,
                restaurantList.description,
                restaurantList.moodTag,
                restaurantList.items.map { item -> RestaurantListResponse.RestaurantListItemDetail(item) },
                savedAt
            );
        }
    }
}
