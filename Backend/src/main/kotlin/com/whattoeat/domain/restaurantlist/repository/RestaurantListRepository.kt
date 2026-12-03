package com.whattoeat.domain.restaurantlist.repository

import com.whattoeat.domain.restaurantlist.entity.RestaurantList
import com.whattoeat.domain.restaurant.entity.MoodTag
import org.springframework.data.domain.Page
import org.springframework.data.domain.Pageable
import org.springframework.data.jpa.repository.JpaRepository
import org.springframework.data.jpa.repository.Query
import org.springframework.data.repository.query.Param

import java.util.Optional

interface RestaurantListRepository : JpaRepository<RestaurantList, Long> {
    // 내 리스트 조회 : 최신 생성 리스트가 위로 오게 id 내림차순
    fun findByUserIdOrderByIdDesc(userId: Long, pageable: Pageable): Page<RestaurantList>

    fun findByUserId(userId: Long, pageable: Pageable): Page<RestaurantList>

    fun findByIdAndUserId(id: Long, userId: Long): Optional<RestaurantList>

    // 단건 상세: user + items + item.restaurant를 한 번에 로딩한다.
    // open-in-view=false 환경에서 컨트롤러가 DTO를 만들 때 지연 로딩이 발생하지 않도록
    // 서비스 트랜잭션 안에서 필요한 그래프를 모두 가져온다.
    @Query("""
        select distinct rl
          from RestaurantList rl
          join fetch rl.user
          left join fetch rl.items i
          left join fetch i.restaurant
         where rl.id = :id
           and rl.deletedAt is null
    """)
    fun findByIdWithItems(@Param("id") id: Long?): Optional<RestaurantList>

    @Query("""
        select distinct rl
          from RestaurantList rl
          join fetch rl.user
          left join fetch rl.items i
          left join fetch i.restaurant
         where rl.id = :id
           and rl.user.id = :userId
           and rl.deletedAt is null
    """)
    fun findByIdAndUserIdWithItems(
        @Param("id") id: Long,
        @Param("userId") userId: Long,
    ): Optional<RestaurantList>

    @Query("""
        select distinct rl
          from RestaurantList rl
          join fetch rl.user
          left join fetch rl.items i
          left join fetch i.restaurant
         where rl.id in :ids
           and rl.deletedAt is null
    """)
    fun findByIdInWithItems(@Param("ids") ids: Collection<Long>): List<RestaurantList>

    // 목록 요약: user/items를 건드리지 않고 한 번의 SQL로 userId, nickname, itemCount까지 만든다.
    // 기존 다건 조회의 1+2N(리스트마다 items 조회 + user 조회)을 제거한다.
    @Query(
        value = """
            select new com.whattoeat.domain.restaurantlist.repository.RestaurantListSummary(
                rl.id, rl.user.id, rl.user.nickname, rl.title, rl.description, rl.moodTag,
                (select count(i.id) from RestaurantListItem i where i.restaurantList.id = rl.id),
                rl.createdAt)
              from RestaurantList rl
             where rl.user.id = :userId
               and rl.deletedAt is null
        """,
        countQuery = """
            select count(rl)
              from RestaurantList rl
             where rl.user.id = :userId
               and rl.deletedAt is null
        """,
    )
    fun findSummariesByUserId(
        @Param("userId") userId: Long,
        pageable: Pageable,
    ): Page<RestaurantListSummary>

    @Query(
        value = """
            select new com.whattoeat.domain.restaurantlist.repository.RestaurantListSummary(
                rl.id, rl.user.id, rl.user.nickname, rl.title, rl.description, rl.moodTag,
                (select count(i.id) from RestaurantListItem i where i.restaurantList.id = rl.id),
                rl.createdAt)
              from RestaurantList rl
             where rl.deletedAt is null
        """,
        countQuery = """
            select count(rl)
              from RestaurantList rl
             where rl.deletedAt is null
        """,
    )
    fun findSummaries(pageable: Pageable): Page<RestaurantListSummary>

    @Query(
        value = """
            select new com.whattoeat.domain.restaurantlist.repository.RestaurantListSummary(
                rl.id, rl.user.id, rl.user.nickname, rl.title, rl.description, rl.moodTag,
                (select count(i.id) from RestaurantListItem i where i.restaurantList.id = rl.id),
                rl.createdAt)
              from RestaurantList rl
             where rl.deletedAt is null
               and rl.moodTag = :moodTag
        """,
        countQuery = """
            select count(rl)
              from RestaurantList rl
             where rl.deletedAt is null
               and rl.moodTag = :moodTag
        """,
    )
    fun findSummariesByMoodTag(
        @Param("moodTag") moodTag: MoodTag,
        pageable: Pageable,
    ): Page<RestaurantListSummary>

    @Query(
        value = """
            select new com.whattoeat.domain.restaurantlist.repository.RestaurantListSummary(
                rl.id, rl.user.id, rl.user.nickname, rl.title, rl.description, rl.moodTag,
                (select count(i.id) from RestaurantListItem i where i.restaurantList.id = rl.id),
                rl.createdAt)
              from RestaurantList rl
             where rl.user.id <> :userId
               and rl.deletedAt is null
        """,
        countQuery = """
            select count(rl)
              from RestaurantList rl
             where rl.user.id <> :userId
               and rl.deletedAt is null
        """,
    )
    fun findSummariesExcludingUser(
        @Param("userId") userId: Long,
        pageable: Pageable,
    ): Page<RestaurantListSummary>

    @Query(
        value = """
            select new com.whattoeat.domain.restaurantlist.repository.RestaurantListSummary(
                rl.id, rl.user.id, rl.user.nickname, rl.title, rl.description, rl.moodTag,
                (select count(i.id) from RestaurantListItem i where i.restaurantList.id = rl.id),
                rl.createdAt)
              from RestaurantList rl
             where rl.user.id <> :userId
               and rl.deletedAt is null
               and rl.moodTag = :moodTag
        """,
        countQuery = """
            select count(rl)
              from RestaurantList rl
             where rl.user.id <> :userId
               and rl.deletedAt is null
               and rl.moodTag = :moodTag
        """,
    )
    fun findSummariesExcludingUserAndMoodTag(
        @Param("userId") userId: Long,
        @Param("moodTag") moodTag: MoodTag,
        pageable: Pageable,
    ): Page<RestaurantListSummary>

    fun findByUserIdNot(userId: Long, pageable: Pageable): Page<RestaurantList>

    fun findAllByMoodTag(moodTag: MoodTag, pageable: Pageable): Page<RestaurantList>

    fun findByUserIdNotAndMoodTag(userId: Long, moodTag: MoodTag, pageable: Pageable): Page<RestaurantList>
}
