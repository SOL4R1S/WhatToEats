package com.whattoeat.domain.comment.repository

import com.whattoeat.domain.comment.entity.Comment
import java.time.LocalDateTime
import org.springframework.data.jpa.repository.EntityGraph
import org.springframework.data.repository.query.Param
import org.springframework.data.jpa.repository.JpaRepository
import org.springframework.data.jpa.repository.Query

interface CommentRepository : JpaRepository<Comment, Long> {
    // 댓글 목록: 작성자(user)를 함께 로딩해 DTO 변환 시 N+1을 제거하고,
    // 숨김(soft delete) 댓글은 제외한다. 기존 삽입 순서를 유지하도록 id 오름차순.
    @EntityGraph(attributePaths = ["user"])
    @Query("select c from Comment c where c.feed.id = :feedId and c.deletedAt is null order by c.id asc")
    fun findByFeedId(@Param("feedId") feedId: Long): List<Comment>

    // FeedListResponse에 댓글 수 넣기 위한 카운트 쿼리 추가
    fun countByFeedId(feedId: Long): Long

    fun deleteAllByFeed_Id(feedId: Long)

    @Query("SELECT c.feed.id, COUNT(c) FROM Comment c WHERE c.feed.id IN :feedIds GROUP BY c.feed.id")
    fun countByFeedIds(@Param("feedIds") feedIds: List<Long>): List<Array<Any>>

    @Query(
        """
        SELECT c.feed.id, COUNT(c)
        FROM Comment c
        WHERE c.feed.id IN :feedIds
          AND c.createdAt >= :since
        GROUP BY c.feed.id
        """,
    )
    fun countRecentCommentsByFeedIds(
        @Param("feedIds") feedIds: List<Long>,
        @Param("since") since: LocalDateTime,
    ): List<Array<Any>>
}
