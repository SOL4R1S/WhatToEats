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
        // ngram 토큰 크기(2)보다 짧은 검색어는 FULLTEXT로 매칭할 수 없으므로 기존 LIKE를 쓴다.
        if (address.length < 2) {
            return restaurantRepository.findByAddressContainingIgnoreCase(address)
        }

        // FULLTEXT(BOOLEAN MODE)는 2글자 토큰 OR 매칭이라 후보가 더 넓을 수 있다.
        // 기존 LIKE와 같은 정확한 부분일치만 남기고, 후보가 없으면 LIKE로 폴백한다.
        val candidates = restaurantRepository.searchByAddressFullText(address)
        val exactMatches = candidates.filter { it.address.contains(address, ignoreCase = true) }
        if (exactMatches.isNotEmpty()) {
            return exactMatches
        }
        return restaurantRepository.findByAddressContainingIgnoreCase(address)
    }
}
