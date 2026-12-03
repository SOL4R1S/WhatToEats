package com.whattoeat.domain.restaurant.service

import com.whattoeat.domain.restaurant.dto.RestaurantRequest
import com.whattoeat.domain.restaurant.entity.Restaurant
import com.whattoeat.domain.restaurant.mapper.toCategory
import com.whattoeat.domain.restaurant.repository.RestaurantRepository
import com.whattoeat.global.exception.RestaurantNotFoundException
import org.springframework.stereotype.Service
import org.springframework.transaction.annotation.Transactional

@Service
class RestaurantService (
    private val restaurantRepository: RestaurantRepository
) {
    @Transactional(readOnly = true)
    fun findByKakaoPlaceId(kakaoPlaceId: String) : Restaurant {
        return restaurantRepository.findByKakaoPlaceId(kakaoPlaceId)
                .orElseThrow{
                    RestaurantNotFoundException("DB에 없는 식당입니다.")
                }
    }


    @Transactional
    fun saveGetKakao(request: RestaurantRequest.FromKakao) : Restaurant {
        return restaurantRepository.findByKakaoPlaceId(request.kakaoPlaceId)
                .orElseGet {
                    restaurantRepository.save(
                            Restaurant(
                                    request.kakaoPlaceId,
                            request.name,
                            toCategory(request.categoryName),
                            request.address,
                            request.roadAddress,
                            defaultIfBlank(request.region1, "지역없음"),
                            defaultIfBlank(request.region2, "지역없음"),
                            request.region3,
                            request.region4,
                            request.phone,
                            request.lat,
                            request.lng
                        )
                    )
                }
    }

    private fun defaultIfBlank(
        value: String?,
        defaultValue: String
    ) : String {
        return value ?: defaultValue
    }

    @Transactional(readOnly = true)
    fun findAll() : List<Restaurant> {
        return restaurantRepository.findAll();
    }

    @Transactional(readOnly = true)
    fun findById(id: Long) : Restaurant {
        return restaurantRepository.findById(id)
                .orElseThrow{
                    RestaurantNotFoundException(id)
                }
    }

    @Transactional(readOnly = true)
    fun searchByName(name: String) : List<Restaurant> {
        // 1순위: FULLTEXT ngram (부분일치도 인덱스 사용, 데이터 커져도 빠름)
        val fullTextResults = restaurantRepository.searchByNameFullText(name)
        if (fullTextResults.isNotEmpty()) {
            return fullTextResults
        }
        // 2순위: 접두어/부분일치 LIKE 폴백 (FULLTEXT가 0건일 때)
        return restaurantRepository.findByNameContainingIgnoreCase(name)
    }

    @Transactional(readOnly = true)
    fun searchByAddress(address: String) : List<Restaurant> {
        // 주소 검색은 기존 LIKE 부분일치 계약을 유지한다.
        // ngram FULLTEXT 후보는 LIKE의 상위집합이 아니다. 불용어 토큰, 구두점/불린 연산자,
        // 악센트를 무시하는 콜레이션(utf8mb4_0900_ai_ci) 때문에 LIKE에만 있는 행이
        // MATCH 결과에서 빠질 수 있어, 후보로 쓰면 응답 행이 줄어든다.
        return restaurantRepository.findByAddressContainingIgnoreCase(address)
    }
}
