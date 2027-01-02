#lang racket/base

;; The default desktop node label: the plain hostname, the DNS domain
;; stripped, with a plain fallback when the host name is unavailable.

(require rackunit
         racket/string
         "client-config.rkt")

(test-case "default name: hostname only"
  (putenv "COMPUTERNAME" "DESKTOP-ABC")
  (putenv "HOSTNAME" "")
  (check-equal? (client-device-name) "DESKTOP-ABC"))

(test-case "domain stripped from the hostname"
  (putenv "COMPUTERNAME" "")
  (putenv "HOSTNAME" "box.example.com")
  (check-equal? (client-device-name) "box"))

(test-case "fallback label when no hostname is known"
  (putenv "COMPUTERNAME" "")
  (putenv "HOSTNAME" "")
  (check-equal? (client-device-name) "Troupe node"))
