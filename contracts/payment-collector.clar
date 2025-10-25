;; payment-collector
;; Facilitates recurring rent payments with flexible scheduling, split payments among roommates,
;; partial payments, late fees, payment reminders, and multi-payment method support.

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u100))
(define-constant err-not-found (err u101))
(define-constant err-unauthorized (err u102))
(define-constant err-invalid-amount (err u103))
(define-constant err-payment-exists (err u104))
(define-constant err-insufficient-payment (err u105))
(define-constant err-already-paid (err u106))
(define-constant err-invalid-date (err u107))
(define-constant err-not-due (err u108))

;; Data Variables
(define-data-var payment-counter uint u0)
(define-data-var late-fee-percentage uint u5) ;; 5% late fee
(define-data-var grace-period-days uint u3) ;; 3 days grace period

;; Data Maps

;; Lease agreements
(define-map leases
  { lease-id: uint }
  {
    landlord: principal,
    property-id: (string-ascii 64),
    rent-amount: uint,
    due-day: uint,
    start-block: uint,
    end-block: uint,
    active: bool
  }
)

;; Tenant information per lease
(define-map tenants
  { lease-id: uint, tenant: principal }
  {
    share-percentage: uint,
    share-amount: uint,
    joined-block: uint,
    active: bool
  }
)

;; Payment records
(define-map payments
  { payment-id: uint }
  {
    lease-id: uint,
    tenant: principal,
    amount: uint,
    due-block: uint,
    paid-block: uint,
    payment-method: (string-ascii 32),
    status: (string-ascii 16),
    late-fee: uint
  }
)

;; Payment plans for partial payments
(define-map payment-plans
  { plan-id: uint }
  {
    lease-id: uint,
    tenant: principal,
    total-amount: uint,
    paid-amount: uint,
    remaining-amount: uint,
    installments: uint,
    installment-amount: uint,
    approved-by-landlord: bool,
    active: bool
  }
)

;; Late fee records
(define-map late-fees
  { payment-id: uint }
  {
    base-amount: uint,
    late-fee-amount: uint,
    days-late: uint,
    applied-block: uint
  }
)

;; Financial reporting data per landlord
(define-map landlord-reports
  { landlord: principal, period: uint }
  {
    total-collected: uint,
    total-late-fees: uint,
    total-outstanding: uint,
    payment-count: uint
  }
)

;; Read-only functions

(define-read-only (get-lease (lease-id uint))
  (map-get? leases { lease-id: lease-id })
)

(define-read-only (get-tenant-info (lease-id uint) (tenant principal))
  (map-get? tenants { lease-id: lease-id, tenant: tenant })
)

(define-read-only (get-payment (payment-id uint))
  (map-get? payments { payment-id: payment-id })
)

(define-read-only (get-payment-plan (plan-id uint))
  (map-get? payment-plans { plan-id: plan-id })
)

(define-read-only (get-late-fee-info (payment-id uint))
  (map-get? late-fees { payment-id: payment-id })
)

(define-read-only (get-landlord-report (landlord principal) (period uint))
  (map-get? landlord-reports { landlord: landlord, period: period })
)

(define-read-only (calculate-late-fee (base-amount uint) (days-late uint))
  (let
    (
      (fee-rate (var-get late-fee-percentage))
      (grace-period (var-get grace-period-days))
    )
    (if (<= days-late grace-period)
      u0
      (* base-amount (/ fee-rate u100))
    )
  )
)

(define-read-only (get-payment-counter)
  (var-get payment-counter)
)

;; Public functions

(define-public (create-lease (lease-id uint) (property-id (string-ascii 64)) (rent-amount uint) (due-day uint) (duration-blocks uint))
  (let
    (
      (start-block stacks-block-height)
      (end-block (+ stacks-block-height duration-blocks))
    )
    (asserts! (> rent-amount u0) err-invalid-amount)
    (asserts! (and (>= due-day u1) (<= due-day u31)) err-invalid-date)
    (ok (map-set leases
      { lease-id: lease-id }
      {
        landlord: tx-sender,
        property-id: property-id,
        rent-amount: rent-amount,
        due-day: due-day,
        start-block: start-block,
        end-block: end-block,
        active: true
      }
    ))
  )
)

(define-public (add-tenant (lease-id uint) (tenant principal) (share-percentage uint))
  (let
    (
      (lease-data (unwrap! (map-get? leases { lease-id: lease-id }) err-not-found))
      (share-amount (/ (* (get rent-amount lease-data) share-percentage) u100))
    )
    (asserts! (is-eq tx-sender (get landlord lease-data)) err-unauthorized)
    (asserts! (<= share-percentage u100) err-invalid-amount)
    (ok (map-set tenants
      { lease-id: lease-id, tenant: tenant }
      {
        share-percentage: share-percentage,
        share-amount: share-amount,
        joined-block: stacks-block-height,
        active: true
      }
    ))
  )
)

(define-public (make-payment (lease-id uint) (amount uint) (payment-method (string-ascii 32)))
  (let
    (
      (lease-data (unwrap! (map-get? leases { lease-id: lease-id }) err-not-found))
      (tenant-data (unwrap! (map-get? tenants { lease-id: lease-id, tenant: tx-sender }) err-unauthorized))
      (payment-id (+ (var-get payment-counter) u1))
      (expected-amount (get share-amount tenant-data))
    )
    (asserts! (get active lease-data) err-not-found)
    (asserts! (get active tenant-data) err-unauthorized)
    (asserts! (>= amount expected-amount) err-insufficient-payment)
    
    (var-set payment-counter payment-id)
    (map-set payments
      { payment-id: payment-id }
      {
        lease-id: lease-id,
        tenant: tx-sender,
        amount: amount,
        due-block: stacks-block-height,
        paid-block: stacks-block-height,
        payment-method: payment-method,
        status: "completed",
        late-fee: u0
      }
    )
    (ok payment-id)
  )
)

(define-public (make-partial-payment (plan-id uint) (amount uint))
  (let
    (
      (plan-data (unwrap! (map-get? payment-plans { plan-id: plan-id }) err-not-found))
      (new-paid-amount (+ (get paid-amount plan-data) amount))
      (new-remaining (- (get total-amount plan-data) new-paid-amount))
    )
    (asserts! (is-eq tx-sender (get tenant plan-data)) err-unauthorized)
    (asserts! (get approved-by-landlord plan-data) err-unauthorized)
    (asserts! (get active plan-data) err-not-found)
    (asserts! (<= new-paid-amount (get total-amount plan-data)) err-invalid-amount)
    
    (ok (map-set payment-plans
      { plan-id: plan-id }
      (merge plan-data {
        paid-amount: new-paid-amount,
        remaining-amount: new-remaining,
        active: (> new-remaining u0)
      })
    ))
  )
)

(define-public (create-payment-plan (plan-id uint) (lease-id uint) (total-amount uint) (installments uint))
  (let
    (
      (tenant-data (unwrap! (map-get? tenants { lease-id: lease-id, tenant: tx-sender }) err-unauthorized))
      (installment-amount (/ total-amount installments))
    )
    (asserts! (> installments u0) err-invalid-amount)
    (asserts! (> total-amount u0) err-invalid-amount)
    (ok (map-set payment-plans
      { plan-id: plan-id }
      {
        lease-id: lease-id,
        tenant: tx-sender,
        total-amount: total-amount,
        paid-amount: u0,
        remaining-amount: total-amount,
        installments: installments,
        installment-amount: installment-amount,
        approved-by-landlord: false,
        active: false
      }
    ))
  )
)

(define-public (approve-payment-plan (plan-id uint))
  (let
    (
      (plan-data (unwrap! (map-get? payment-plans { plan-id: plan-id }) err-not-found))
      (lease-data (unwrap! (map-get? leases { lease-id: (get lease-id plan-data) }) err-not-found))
    )
    (asserts! (is-eq tx-sender (get landlord lease-data)) err-unauthorized)
    (ok (map-set payment-plans
      { plan-id: plan-id }
      (merge plan-data { approved-by-landlord: true, active: true })
    ))
  )
)

(define-public (apply-late-fee (payment-id uint) (days-late uint))
  (let
    (
      (payment-data (unwrap! (map-get? payments { payment-id: payment-id }) err-not-found))
      (lease-data (unwrap! (map-get? leases { lease-id: (get lease-id payment-data) }) err-not-found))
      (base-amount (get amount payment-data))
      (late-fee-amount (calculate-late-fee base-amount days-late))
    )
    (asserts! (is-eq tx-sender (get landlord lease-data)) err-unauthorized)
    (map-set late-fees
      { payment-id: payment-id }
      {
        base-amount: base-amount,
        late-fee-amount: late-fee-amount,
        days-late: days-late,
        applied-block: stacks-block-height
      }
    )
    (ok (map-set payments
      { payment-id: payment-id }
      (merge payment-data { late-fee: late-fee-amount })
    ))
  )
)

(define-public (update-late-fee-settings (new-percentage uint) (new-grace-period uint))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    (var-set late-fee-percentage new-percentage)
    (var-set grace-period-days new-grace-period)
    (ok true)
  )
)

(define-public (generate-landlord-report (landlord principal) (period uint))
  (let
    (
      (existing-report (default-to 
        { total-collected: u0, total-late-fees: u0, total-outstanding: u0, payment-count: u0 }
        (map-get? landlord-reports { landlord: landlord, period: period })
      ))
    )
    (ok (map-set landlord-reports
      { landlord: landlord, period: period }
      existing-report
    ))
  )
)

(define-public (deactivate-lease (lease-id uint))
  (let
    (
      (lease-data (unwrap! (map-get? leases { lease-id: lease-id }) err-not-found))
    )
    (asserts! (is-eq tx-sender (get landlord lease-data)) err-unauthorized)
    (ok (map-set leases
      { lease-id: lease-id }
      (merge lease-data { active: false })
    ))
  )
)

;; title: payment-collector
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

