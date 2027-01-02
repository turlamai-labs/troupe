#lang racket/base

;; Updater trust chain — exercised with a fixture key so the test never
;; touches the release key: a signed wrapper verifies, a tampered payload
;; is rejected, a wrong key id is rejected, and a newer manifest yields a
;; candidate for this platform/architecture.

(require crypto
         (only-in crypto/libcrypto libcrypto-factory)
         glaze/update
         json
         net/base64
         racket/string
         rackunit
         "updater.rkt")

(crypto-factories (list libcrypto-factory))

(define fixture-private (generate-private-key 'eddsa '((curve ed25519))))
(define fixture-public
  (datum->pk-key (pk-key->datum fixture-private 'rkt-public) 'rkt-public))

(define (b64 value) (string-trim (bytes->string/utf-8 (base64-encode value ""))))

(define (artifact platform arch)
  (update-artifact platform arch
                  (format "https://example.invalid/Troupe-9.9.9-~a-~a.zip" platform arch)
                  (make-string 64 #\0)
                  1234
                  'zip
                  '()
                  #f
                  'app))

(define manifest
  (update-manifest app-identifier
                   "9.9.9"
                   1
                   'stable
                   "2026-12-22T00:00:00Z"
                   "0.0.0"
                   #f
                   #t
                   100
                   (list (artifact 'windows 'x64)
                         (artifact 'macos 'arm64)
                         (artifact 'macos 'x64)
                         (artifact 'linux 'x64)
                         (artifact 'linux 'arm64))))

(define payload (update-manifest->payload-bytes manifest))
(define signature (pk-sign fixture-private payload))

(define (wrapper #:key-id [key-id update-key-id] #:payload-bytes [p payload])
  (string->bytes/utf-8
   (jsexpr->string
    (hasheq 'schema 1
            'payload (b64 p)
            'signature (hasheq 'algorithm "ed25519"
                               'key_id key-id
                               'value (b64 signature))))))

;; The embedded key parses and is an Ed25519 SPKI (44-byte DER, 60 base64
;; chars).
(check-true (pk-key? (embedded-public-key)))
(check-equal? (string-length update-public-key-b64) 60)

;; A correctly signed wrapper verifies and yields the manifest.
(define verified
  (verify-manifest-signature (open-input-bytes (wrapper))
                             #:public-key fixture-public))
(check-equal? (update-manifest-version verified) "9.9.9")
(check-equal? (length (update-manifest-artifacts verified)) 5)

;; A tampered payload (one byte flipped in the version) is rejected.
(define tampered (bytes-copy payload))
(bytes-set! tampered 0 (if (= (bytes-ref tampered 0) 65) 66 65))
(check-exn exn:fail?
           (lambda ()
             (verify-manifest-signature (open-input-bytes (wrapper #:payload-bytes tampered))
                                       #:public-key fixture-public)))

;; A wrapper signed under another key id is rejected before the payload
;; is even looked at.
(check-exn exn:fail?
           (lambda ()
             (verify-manifest-signature (open-input-bytes (wrapper #:key-id "someone-else"))
                                       #:public-key fixture-public)))

;; The release guard: the key that signs must match the embedded public
;; key. With the fixture key injected the chain works; the production
;; path uses the embedded key (checked by scripts/make-update-manifest.sh
;; at release time).
(check-exn exn:fail?
           (lambda ()
             (verify-manifest-signature (open-input-bytes (wrapper)))))

;; Selection: this platform/architecture finds its artifact in a newer
;; manifest and nothing in one that is not newer than the current version.
(define (config current)
  (updater-config app-identifier current 'stable
                  (case (system-type 'os) [(macosx) 'macos] [(windows) 'windows] [else 'linux])
                  (case (system-type 'arch) [(aarch64 arm64) 'arm64] [else 'x64])
                  fixture-public
                  update-key-id
                  0
                  (* 800 1024 1024)))
(define candidate (select-update (config "0.1.0") verified))
(check-true (and candidate #t))
(check-equal? (update-manifest-version (update-candidate-manifest candidate)) "9.9.9")
(check-false (select-update (config "9.9.9") verified))
