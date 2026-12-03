package com.whattoeat.domain.restaurant.service

import com.whattoeat.domain.restaurant.entity.Restaurant
import com.whattoeat.domain.restaurant.repository.RestaurantRepository
import org.assertj.core.api.Assertions.assertThat
import org.junit.jupiter.api.Test
import org.junit.jupiter.api.extension.ExtendWith
import org.mockito.BDDMockito.given
import org.mockito.InjectMocks
import org.mockito.Mock
import org.mockito.junit.jupiter.MockitoExtension

@ExtendWith(MockitoExtension::class)
class RestaurantServiceTest {

    @Mock
    lateinit var restaurantRepository: RestaurantRepository

    @InjectMocks
    lateinit var restaurantService: RestaurantService

    private fun restaurant(
        id: Long,
        name: String,
        address: String
    ): Restaurant {
        val r = Restaurant(
            kakaoPlaceId = "kakao-$id",
            name = name,
            category = com.whattoeat.domain.restaurant.entity.Category.KOREAN,
            address = address,
            roadAddress = null,
            region1 = "부산",
            region2 = "해운대구",
            region3 = null,
            region4 = null,
            phone = null,
            lat = 35.1,
            lng = 129.1
        )
        org.springframework.test.util.ReflectionTestUtils.setField(r, "id", id)
        return r
    }

    @Test
    fun `이름 검색 - FULLTEXT가 결과 있으면 그대로 반환`() {
        given(restaurantRepository.searchByNameFullText("해운대"))
            .willReturn(listOf(restaurant(1L, "해운대 맛집", "부산 해운대구"), restaurant(2L, "해운대 회센터", "부산 해운대구")))

        val result = restaurantService.searchByName("해운대")

        assertThat(result).hasSize(2)
        assertThat(result.map { it.name }).containsExactly("해운대 맛집", "해운대 회센터")
    }

    @Test
    fun `이름 검색 - FULLTEXT 0건이면 LIKE로 폴백`() {
        given(restaurantRepository.searchByNameFullText("해운대"))
            .willReturn(emptyList())
        given(restaurantRepository.findByNameContainingIgnoreCase("해운대"))
            .willReturn(listOf(restaurant(3L, "해운대암소갈비집", "부산 해운대구")))

        val result = restaurantService.searchByName("해운대")

        assertThat(result).hasSize(1)
        assertThat(result[0].name).isEqualTo("해운대암소갈비집")
    }

    @Test
    fun `주소 LIKE 검색 - 부분 일치 반환`() {
        given(restaurantRepository.findByAddressContainingIgnoreCase("수영구"))
            .willReturn(listOf(restaurant(1L, "광안리 맛집", "부산 수영구 광안동")))

        val result = restaurantService.searchByAddress("수영구")

        assertThat(result).hasSize(1)
        assertThat(result[0].address).contains("수영구")
    }

    @Test
    fun `주소 검색 - 리포지토리 LIKE 결과를 걸러내지 않고 그대로 반환한다`() {
        val firstMatch = restaurant(1L, "해운대 맛집", "부산광역시 해운대구 우동 123-4")
        val secondMatch = restaurant(2L, "광안리 국밥", "부산광역시 해운대구 우동 123-4 2층")
        given(restaurantRepository.findByAddressContainingIgnoreCase("123-4"))
            .willReturn(listOf(firstMatch, secondMatch))

        val result = restaurantService.searchByAddress("123-4")

        assertThat(result).containsExactly(firstMatch, secondMatch)
    }

    @Test
    fun `주소 검색 - 악센트, 대소문자 차이 행을 포함한 LIKE 결과를 그대로 반환한다`() {
        val plain = restaurant(1L, "카페", "Cafe Central, Wien")
        val accented = restaurant(2L, "카페2", "CAFÉ CENTRAL, WIEN")
        given(restaurantRepository.findByAddressContainingIgnoreCase("Cafe Central"))
            .willReturn(listOf(plain, accented))

        val result = restaurantService.searchByAddress("Cafe Central")

        assertThat(result).containsExactly(plain, accented)
    }

    @Test
    fun `이름 검색 - FULLTEXT와 LIKE 모두 결과 없으면 빈 목록`() {
        given(restaurantRepository.searchByNameFullText("없는식당"))
            .willReturn(emptyList())
        given(restaurantRepository.findByNameContainingIgnoreCase("없는식당"))
            .willReturn(emptyList())

        val result = restaurantService.searchByName("없는식당")

        assertThat(result).isEmpty()
    }
}
