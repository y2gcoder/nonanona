package app.nonanona.supabase

import app.nonanona.feature.account.SignInFailure

/** Auth 응답을 로그인 실패로 옮긴다. 정해 둔 코드가 아니면 Unknown이다. */
internal fun signInFailure(outcome: Outcome): SignInFailure =
    when {
        outcome is Outcome.Transport -> SignInFailure.Network
        outcome is Outcome.Http && (outcome.status == 429 || outcome.code == "over_request_rate_limit") -> SignInFailure.Unavailable
        outcome is Outcome.Http && outcome.status >= 500 -> SignInFailure.Unavailable
        else -> SignInFailure.Unknown
    }
