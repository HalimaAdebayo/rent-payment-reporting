;; credit-reporter
;; Reports positive rent payment history to major credit bureaus, documents payment patterns,
;; enables dispute resolution, generates verification letters, and protects tenant data privacy.

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u200))
(define-constant err-not-found (err u201))
(define-constant err-unauthorized (err u202))
(define-constant err-invalid-status (err u203))
(define-constant err-already-reported (err u204))
(define-constant err-dispute-exists (err u205))
(define-constant err-invalid-bureau (err u206))
(define-constant err-report-not-submitted (err u207))

;; Data Variables
(define-data-var report-counter uint u0)
(define-data-var dispute-counter uint u0)
(define-data-var verification-counter uint u0)

;; Data Maps

;; Credit reports submitted to bureaus
(define-map credit-reports
  { report-id: uint }
  {
    tenant: principal,
    property-id: (string-ascii 64),
    payment-status: (string-ascii 16),
    payment-amount: uint,
    payment-date: uint,
    due-date: uint,
    days-late: uint,
    report-date: uint,
    bureau: (string-ascii 32),
    submitted: bool,
    disputed: bool
  }
)

;; Tenant payment history
(define-map payment-history
  { tenant: principal, period: uint }
  {
    on-time-payments: uint,
    late-payments: uint,
    missed-payments: uint,
    total-payments: uint,
    total-amount-paid: uint,
    current-streak: uint,
    longest-streak: uint,
    credit-score-impact: int
  }
)

;; Dispute records
(define-map disputes
  { dispute-id: uint }
  {
    report-id: uint,
    tenant: principal,
    dispute-reason: (string-ascii 256),
    filed-date: uint,
    status: (string-ascii 16),
    resolution: (string-ascii 256),
    resolved-date: uint,
    landlord-response: (string-ascii 256)
  }
)

;; Verification letters
(define-map verification-letters
  { verification-id: uint }
  {
    tenant: principal,
    request-date: uint,
    purpose: (string-ascii 64),
    start-period: uint,
    end-period: uint,
    on-time-count: uint,
    late-count: uint,
    total-amount-paid: uint,
    generated: bool,
    letter-hash: (buff 32)
  }
)

;; Credit bureau registrations
(define-map credit-bureaus
  { bureau-name: (string-ascii 32) }
  {
    registered: bool,
    api-endpoint: (string-ascii 128),
    active: bool,
    reports-submitted: uint
  }
)

;; Tenant privacy settings
(define-map privacy-settings
  { tenant: principal }
  {
    allow-reporting: bool,
    share-payment-amount: bool,
    share-only-positive: bool,
    opted-in-date: uint,
    bureaus-allowed: (list 5 (string-ascii 32))
  }
)

;; Reporting removals (for resolved disputes)
(define-map report-removals
  { removal-id: uint }
  {
    report-id: uint,
    tenant: principal,
    landlord: principal,
    removal-reason: (string-ascii 256),
    removal-date: uint,
    bureau-notified: bool
  }
)

;; Read-only functions

(define-read-only (get-credit-report (report-id uint))
  (map-get? credit-reports { report-id: report-id })
)

(define-read-only (get-payment-history (tenant principal) (period uint))
  (map-get? payment-history { tenant: tenant, period: period })
)

(define-read-only (get-dispute (dispute-id uint))
  (map-get? disputes { dispute-id: dispute-id })
)

(define-read-only (get-verification-letter (verification-id uint))
  (map-get? verification-letters { verification-id: verification-id })
)

(define-read-only (get-privacy-settings (tenant principal))
  (map-get? privacy-settings { tenant: tenant })
)

(define-read-only (get-credit-bureau (bureau-name (string-ascii 32)))
  (map-get? credit-bureaus { bureau-name: bureau-name })
)

(define-read-only (get-report-counter)
  (var-get report-counter)
)

(define-read-only (get-dispute-counter)
  (var-get dispute-counter)
)

(define-read-only (calculate-credit-impact (on-time uint) (late uint) (missed uint))
  (let
    (
      (total (+ (+ on-time late) missed))
      (on-time-percentage (if (> total u0) (/ (* on-time u100) total) u0))
    )
    (if (>= on-time-percentage u95)
      10
      (if (>= on-time-percentage u80)
        5
        (if (>= on-time-percentage u60)
          0
          -10
        )
      )
    )
  )
)

;; Public functions

(define-public (register-credit-bureau (bureau-name (string-ascii 32)) (api-endpoint (string-ascii 128)))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (ok (map-set credit-bureaus
      { bureau-name: bureau-name }
      {
        registered: true,
        api-endpoint: api-endpoint,
        active: true,
        reports-submitted: u0
      }
    ))
  )
)

(define-public (set-privacy-settings (allow-reporting bool) (share-amount bool) (share-only-positive bool) (bureaus (list 5 (string-ascii 32))))
  (ok (map-set privacy-settings
    { tenant: tx-sender }
    {
      allow-reporting: allow-reporting,
      share-payment-amount: share-amount,
      share-only-positive: share-only-positive,
      opted-in-date: stacks-block-height,
      bureaus-allowed: bureaus
    }
  ))
)

(define-public (submit-credit-report (tenant principal) (property-id (string-ascii 64)) (payment-status (string-ascii 16)) (payment-amount uint) (payment-date uint) (due-date uint) (days-late uint) (bureau (string-ascii 32)))
  (let
    (
      (report-id (+ (var-get report-counter) u1))
      (privacy (map-get? privacy-settings { tenant: tenant }))
      (bureau-data (unwrap! (map-get? credit-bureaus { bureau-name: bureau }) err-invalid-bureau))
    )
    (asserts! (get active bureau-data) err-invalid-bureau)
    (match privacy
      settings (asserts! (get allow-reporting settings) err-unauthorized)
      true
    )
    
    (var-set report-counter report-id)
    (map-set credit-reports
      { report-id: report-id }
      {
        tenant: tenant,
        property-id: property-id,
        payment-status: payment-status,
        payment-amount: payment-amount,
        payment-date: payment-date,
        due-date: due-date,
        days-late: days-late,
        report-date: stacks-block-height,
        bureau: bureau,
        submitted: true,
        disputed: false
      }
    )
    (ok report-id)
  )
)

(define-public (update-payment-history (tenant principal) (period uint) (payment-status (string-ascii 16)) (amount uint))
  (let
    (
      (existing-history (default-to
        { on-time-payments: u0, late-payments: u0, missed-payments: u0, total-payments: u0, total-amount-paid: u0, current-streak: u0, longest-streak: u0, credit-score-impact: 0 }
        (map-get? payment-history { tenant: tenant, period: period })
      ))
      (is-on-time (is-eq payment-status "on-time"))
      (is-late (is-eq payment-status "late"))
      (is-missed (is-eq payment-status "missed"))
      (new-on-time (if is-on-time (+ (get on-time-payments existing-history) u1) (get on-time-payments existing-history)))
      (new-late (if is-late (+ (get late-payments existing-history) u1) (get late-payments existing-history)))
      (new-missed (if is-missed (+ (get missed-payments existing-history) u1) (get missed-payments existing-history)))
      (new-total (+ (get total-payments existing-history) u1))
      (new-amount (+ (get total-amount-paid existing-history) amount))
      (new-streak (if is-on-time (+ (get current-streak existing-history) u1) u0))
      (new-longest (if (> new-streak (get longest-streak existing-history)) new-streak (get longest-streak existing-history)))
      (new-impact (calculate-credit-impact new-on-time new-late new-missed))
    )
    (ok (map-set payment-history
      { tenant: tenant, period: period }
      {
        on-time-payments: new-on-time,
        late-payments: new-late,
        missed-payments: new-missed,
        total-payments: new-total,
        total-amount-paid: new-amount,
        current-streak: new-streak,
        longest-streak: new-longest,
        credit-score-impact: new-impact
      }
    ))
  )
)

(define-public (file-dispute (report-id uint) (dispute-reason (string-ascii 256)))
  (let
    (
      (report-data (unwrap! (map-get? credit-reports { report-id: report-id }) err-not-found))
      (dispute-id (+ (var-get dispute-counter) u1))
    )
    (asserts! (is-eq tx-sender (get tenant report-data)) err-unauthorized)
    (asserts! (not (get disputed report-data)) err-dispute-exists)
    
    (var-set dispute-counter dispute-id)
    (map-set disputes
      { dispute-id: dispute-id }
      {
        report-id: report-id,
        tenant: tx-sender,
        dispute-reason: dispute-reason,
        filed-date: stacks-block-height,
        status: "pending",
        resolution: "",
        resolved-date: u0,
        landlord-response: ""
      }
    )
    (ok (map-set credit-reports
      { report-id: report-id }
      (merge report-data { disputed: true })
    ))
  )
)

(define-public (resolve-dispute (dispute-id uint) (resolution (string-ascii 256)) (landlord-response (string-ascii 256)))
  (let
    (
      (dispute-data (unwrap! (map-get? disputes { dispute-id: dispute-id }) err-not-found))
    )
    (ok (map-set disputes
      { dispute-id: dispute-id }
      (merge dispute-data {
        status: "resolved",
        resolution: resolution,
        resolved-date: stacks-block-height,
        landlord-response: landlord-response
      })
    ))
  )
)

(define-public (generate-verification-letter (tenant principal) (purpose (string-ascii 64)) (start-period uint) (end-period uint))
  (let
    (
      (verification-id (+ (var-get verification-counter) u1))
      (history (unwrap! (map-get? payment-history { tenant: tenant, period: end-period }) err-not-found))
      (letter-data (concat (unwrap-panic (to-consensus-buff? tenant)) (unwrap-panic (to-consensus-buff? start-period))))
    )
    (asserts! (is-eq tx-sender tenant) err-unauthorized)
    (var-set verification-counter verification-id)
    (ok (map-set verification-letters
      { verification-id: verification-id }
      {
        tenant: tenant,
        request-date: stacks-block-height,
        purpose: purpose,
        start-period: start-period,
        end-period: end-period,
        on-time-count: (get on-time-payments history),
        late-count: (get late-payments history),
        total-amount-paid: (get total-amount-paid history),
        generated: true,
        letter-hash: (sha256 letter-data)
      }
    ))
  )
)

(define-public (remove-report (report-id uint) (landlord principal) (removal-reason (string-ascii 256)))
  (let
    (
      (report-data (unwrap! (map-get? credit-reports { report-id: report-id }) err-not-found))
      (removal-id (+ (var-get report-counter) u1))
    )
    (asserts! (get submitted report-data) err-report-not-submitted)
    (map-set report-removals
      { removal-id: removal-id }
      {
        report-id: report-id,
        tenant: (get tenant report-data),
        landlord: landlord,
        removal-reason: removal-reason,
        removal-date: stacks-block-height,
        bureau-notified: false
      }
    )
    (ok (map-set credit-reports
      { report-id: report-id }
      (merge report-data { submitted: false })
    ))
  )
)

(define-public (deactivate-bureau (bureau-name (string-ascii 32)))
  (let
    (
      (bureau-data (unwrap! (map-get? credit-bureaus { bureau-name: bureau-name }) err-not-found))
    )
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (ok (map-set credit-bureaus
      { bureau-name: bureau-name }
      (merge bureau-data { active: false })
    ))
  )
)

(define-public (mark-bureau-notified (removal-id uint))
  (let
    (
      (removal-data (unwrap! (map-get? report-removals { removal-id: removal-id }) err-not-found))
    )
    (ok (map-set report-removals
      { removal-id: removal-id }
      (merge removal-data { bureau-notified: true })
    ))
  )
)

;; title: credit-reporter
;; version:
;; summary:
;; description:

;; traits
;;

;; token definitions
;;

;; constants
;;

;; data vars
;;

;; data maps
;;

;; public functions
;;

;; read only functions
;;

;; private functions
;;

