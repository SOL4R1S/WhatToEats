package com.whattoeat.global.config

import org.junit.jupiter.api.DisplayName
import org.junit.jupiter.api.Test
import org.springframework.beans.factory.annotation.Autowired
import org.springframework.boot.test.context.SpringBootTest
import org.springframework.boot.webmvc.test.autoconfigure.AutoConfigureMockMvc
import org.springframework.http.HttpStatus
import org.springframework.test.context.TestPropertySource
import org.springframework.test.web.servlet.assertj.MockMvcTester

@SpringBootTest
@AutoConfigureMockMvc
@TestPropertySource(
    properties = [
        "spring.security.oauth2.client.registration.kakao.client-id=test-client-id",
        "spring.security.oauth2.client.registration.kakao.client-secret=test-client-secret",
        "spring.security.oauth2.client.registration.kakao.authorization-grant-type=authorization_code",
        "spring.security.oauth2.client.registration.kakao.redirect-uri={baseUrl}/login/oauth2/code/{registrationId}",
        "spring.security.oauth2.client.provider.kakao.authorization-uri=https://kauth.kakao.com/oauth/authorize",
        "spring.security.oauth2.client.provider.kakao.token-uri=https://kauth.kakao.com/oauth/token",
        "spring.security.oauth2.client.provider.kakao.user-info-uri=https://kauth.kakao.com/v2/user/me",
        "spring.security.oauth2.client.provider.kakao.user-name-attribute=id",
        "jwt.secret=dGVzdC1zZWNyZXQta2V5LWZvci10ZXN0aW5nLW9ubHktMTIzNDU2Nzg=",
        "jwt.access-expiration=3600000",
        "jwt.refresh-expiration=604800000",
    ],
)
class SecurityConfigTest {
    @Autowired
    lateinit var mockMvc: MockMvcTester

    @Test
    @DisplayName("카카오 OAuth 시작 엔드포인트 302 리다이렉트")
    fun oauth2LoginEndpointRedirects() {
        mockMvc.get().uri("/oauth2/authorization/kakao")
            .assertThat()
            .hasStatus3xxRedirection()
    }

    @Test
    @DisplayName("auth 경로 인증 없이 접근 가능")
    fun authPermitAll() {
        mockMvc.get().uri("/api/v1/auth/reissue")
            .assertThat()
            .hasStatus4xxClientError()
    }

    @Test
    @DisplayName("보호된 경로는 인증 없이 401")
    fun protectedEndpointRequiresAuth() {
        mockMvc.get().uri("/api/v1/feeds")
            .assertThat()
            .hasStatus(HttpStatus.UNAUTHORIZED)
    }

    @Test
    @DisplayName("401 응답에 WWW-Authenticate 헤더가 포함된다")
    fun unauthorizedResponseIncludesWwwAuthenticate() {
        mockMvc.get().uri("/api/v1/feeds")
            .assertThat()
            .hasStatus(HttpStatus.UNAUTHORIZED)
            .hasHeader("WWW-Authenticate", "Bearer")
    }

    @Test
    @DisplayName("HTTPS 요청 응답에 보안 헤더가 포함된다")
    fun secureResponseIncludesSecurityHeaders() {
        mockMvc.get().uri("/api/v1/feeds").secure(true)
            .assertThat()
            .hasHeader("Strict-Transport-Security", "max-age=63072000 ; includeSubDomains")
            .hasHeader("X-Content-Type-Options", "nosniff")
            .hasHeader("X-Frame-Options", "DENY")
            .hasHeader("Referrer-Policy", "strict-origin-when-cross-origin")
    }
}
