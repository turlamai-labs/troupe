#lang racket/base

;; The default desktop node label: "<Platform> · <hostname>", the DNS domain
;; stripped, with a plain fallback when the host name is unavailable.

(require rackunit
         racket/list
         racket/string
         "client-config.rkt")

(define expected-platform
  (case (system-type 'os)
    [(windows) "Windows"] [(macos) "macOS"] [else "Linux"]))

(test-case "default name: Platform · hostname"
  (putenv "COMPUTERNAME" "DESKTOP-ABC")
  (putenv "HOSTNAME" "")
  (define parts (string-split (client-device-name) " · "))
  (check-equal? (length parts) 2)
  (check-equal? (first parts) expected-platform)
  (check-equal? (second parts) "DESKTOP-ABC"))

(test-case "domain stripped from the hostname"
  (putenv "COMPUTERNAME" "")
  (putenv "HOSTNAME" "box.example.com")
  (define parts (string-split (client-device-name) " · "))
  (check-equal? (second parts) "box"))

(test-case "fallback label when no hostname is known"
  (putenv "COMPUTERNAME" "")
  (putenv "HOSTNAME" "")
  (check-equal? (client-device-name) "Troupe node"))
