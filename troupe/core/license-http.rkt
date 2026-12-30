#lang racket/base

;; Activation-code routes for the hosted service. The admin generates
;; codes; a visitor redeems one to open an account; a signed-in account
;; renews with another. The Core registry is license.rkt; this module
;; only turns requests into registry calls and responses.

(require glaze
         glaze/api-macros
         glaze/types
         (only-in racket/string string-trim)
         (only-in web-server/http/request-structs header)
         (only-in "account-id.rkt" default-account)
         (only-in "accounts.rkt" accounts-load account-record account-create!
                  account-remove! session-open! session-account)
         (only-in "account-http.rkt" current-http-request request-admin
                  request-session-token request-device-name session-cookie
                  account->value json-response/status)
         "license.rkt")

(provide license-routes)

(define (session-headers token)
  (list (session-cookie token)
        (header #"X-Troupe-Session" (string->bytes/utf-8 token))))

(define (code-value c)
  (define v (license-value c))
  (define by (hash-ref v 'redeemedBy #f))
  (if by
      (hash-set v 'redeemedName (let ([a (account-record by)]) (and a (hash-ref a 'name ""))))
      v))

(define-api-routes license-routes
  ;; The admin mints codes: each one carries a validity period. Payment
  ;; plugs into this step later; today the code is all the entitlement
  ;; there is.
  [(POST "api/license/codes/create" #:returns GValue)
   (license-codes-create [days GInt64] [note GString ""] [count GInt64 1])
   (define admin (request-admin (current-http-request)))
   (cond
     [(not admin) (error-response 403 "admin only" "forbidden")]
     [(or (< days 1) (> days 3650) (< count 1) (> count 20))
      (error-response 400 "days and count are out of range" "invalid-args")]
     [else
      (define codes
        (for/list ([_ (in-range count)])
          (code-value (license-record (license-create! days (string-trim note))))))
      (hasheq 'ok #t 'codes codes)])]

  [(POST "api/license/codes" #:returns GValue)
   (license-codes)
   (if (request-admin (current-http-request))
       (hasheq 'ok #t 'codes (map code-value (license-list)))
       (error-response 403 "admin only" "forbidden"))]

  [(POST "api/license/codes/revoke" #:returns GValue)
   (license-codes-revoke [code GString])
   (define admin (request-admin (current-http-request)))
   (cond
     [(not admin) (error-response 403 "admin only" "forbidden")]
     [(not (license-revoke! code)) (error-response 404 "no such code" "no-such-code")]
     [else (hasheq 'ok #t)])]

  ;; Open, no session: a visitor redeems a code to open an account. The
  ;; first account of an installation takes over the default directory,
  ;; the same rule the claim route follows.
  [(POST "api/license/redeem" #:returns GValue)
   (license-redeem [code GString] [name GString] [password GString])
   (define req (current-http-request))
   (define trimmed-name (string-trim name))
   (cond
     [(< (string-length trimmed-name) 1)
      (error-response 400 "name required" "invalid-args")]
     [(< (string-length (string-trim password)) 8)
      (error-response 400 "password too short (8 characters at least)" "weak-password")]
     [(for/or ([a (in-list (accounts-load))])
        (string=? (string-trim (hash-ref a 'name "")) trimmed-name))
      (error-response 409 "name taken" "name-taken")]
     [(not (license-usable? code))
      (error-response 404 "no such code" "no-such-code")]
     [else
      (define first? (null? (accounts-load)))
      (define account
        (if first?
            (account-create! trimmed-name password #:id default-account)
            (account-create! trimmed-name password)))
      (define id (hash-ref account 'id))
      (define record (license-redeem! code id))
      (if (not record)
          (begin (account-remove! id)
                 (error-response 404 "no such code" "no-such-code"))
          (let ([token (session-open! trimmed-name password (request-device-name req))])
            (json-response/status 200 (hasheq 'ok #t 'account (account->value (account-record id)))
                                  (session-headers token))))])]

  ;; Signed in (a session of an expired account still reaches here): a
  ;; new code extends the current expiry, from max(now, expiry).
  [(POST "api/license/renew" #:returns GValue)
   (license-renew [code GString])
   (define req (current-http-request))
   (define token (request-session-token req))
   (define id (and token (session-account token)))
   (cond
     [(not id) (error-response 401 "account required" "account-required")]
     [(not (license-renew! code id)) (error-response 404 "no such code" "no-such-code")]
     [else (hasheq 'ok #t 'account (account->value (account-record id)))])])
