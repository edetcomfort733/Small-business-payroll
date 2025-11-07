;; Small Business Payroll - Payroll Processor Contract
;; Manages employee payments, tax withholdings, and compliance reporting

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-unauthorized (err u100))
(define-constant err-not-found (err u101))
(define-constant err-already-exists (err u102))
(define-constant err-invalid-params (err u103))
(define-constant err-insufficient-funds (err u104))
(define-constant err-payment-failed (err u105))
(define-constant err-inactive-employee (err u106))

;; Employment types
(define-constant employment-hourly u1)
(define-constant employment-salaried u2)

;; Employment status
(define-constant status-active u1)
(define-constant status-terminated u2)
(define-constant status-on-leave u3)

;; Pay frequency
(define-constant frequency-biweekly u1)
(define-constant frequency-semimonthly u2)
(define-constant frequency-monthly u3)

;; Tax rate constants (simplified, in basis points = 0.01%)
(define-constant federal-tax-rate u1200) ;; 12%
(define-constant social-security-rate u620) ;; 6.2%
(define-constant medicare-rate u145) ;; 1.45%
(define-constant state-tax-rate u500) ;; 5%
(define-constant futa-rate u60) ;; 0.6%

;; Data Variables
(define-data-var employee-nonce uint u0)
(define-data-var payroll-run-nonce uint u0)
(define-data-var pay-stub-nonce uint u0)
(define-data-var company-balance uint u0)
(define-data-var total-tax-liability uint u0)

;; Data Maps

;; Employee registry
(define-map employees
    { employee-id: uint }
    {
        employee-hash: (buff 32),
        employer: principal,
        employment-type: uint,
        hourly-rate: uint,
        annual-salary: uint,
        status: uint,
        withholding-allowances: uint,
        state-code: (string-ascii 2),
        hired-date: uint,
        ytd-gross: uint,
        ytd-federal-tax: uint,
        ytd-state-tax: uint,
        ytd-fica: uint
    }
)

;; Employer registry
(define-map employers
    { employer: principal }
    {
        company-name: (string-ascii 128),
        ein: (string-ascii 64),
        registered-at: uint,
        active-employees: uint,
        total-payroll-ytd: uint
    }
)

;; Payroll runs
(define-map payroll-runs
    { run-id: uint }
    {
        employer: principal,
        pay-period-start: uint,
        pay-period-end: uint,
        pay-date: uint,
        total-gross: uint,
        total-net: uint,
        total-taxes: uint,
        employee-count: uint,
        executed-at: uint
    }
)

;; Pay stubs
(define-map pay-stubs
    { stub-id: uint }
    {
        employee-id: uint,
        run-id: uint,
        regular-hours: uint,
        overtime-hours: uint,
        gross-pay: uint,
        federal-tax: uint,
        state-tax: uint,
        social-security: uint,
        medicare: uint,
        deductions: uint,
        net-pay: uint,
        pay-date: uint
    }
)

;; Employee deductions
(define-map employee-deductions
    { employee-id: uint, deduction-type: (string-ascii 64) }
    {
        amount-per-period: uint,
        is-percentage: bool,
        is-active: bool
    }
)

;; Tax deposits
(define-map tax-deposits
    { deposit-id: uint }
    {
        employer: principal,
        quarter: uint,
        year: uint,
        federal-amount: uint,
        state-amount: uint,
        fica-amount: uint,
        deposited-at: uint
    }
)

;; Read-only functions

;; Get employee details
(define-read-only (get-employee (employee-id uint))
    (map-get? employees { employee-id: employee-id })
)

;; Get employer details
(define-read-only (get-employer (employer principal))
    (map-get? employers { employer: employer })
)

;; Get payroll run details
(define-read-only (get-payroll-run (run-id uint))
    (map-get? payroll-runs { run-id: run-id })
)

;; Get pay stub details
(define-read-only (get-pay-stub (stub-id uint))
    (map-get? pay-stubs { stub-id: stub-id })
)

;; Get employee deduction
(define-read-only (get-employee-deduction (employee-id uint) (deduction-type (string-ascii 64)))
    (map-get? employee-deductions { employee-id: employee-id, deduction-type: deduction-type })
)

;; Calculate gross pay for hourly employee
(define-read-only (calculate-hourly-gross (hourly-rate uint) (regular-hours uint) (overtime-hours uint))
    (let
        (
            (regular-pay (* hourly-rate regular-hours))
            (overtime-pay (* (* hourly-rate u15) (/ overtime-hours u10))) ;; 1.5x overtime
        )
        (ok (+ regular-pay overtime-pay))
    )
)

;; Calculate federal tax withholding (simplified)
(define-read-only (calculate-federal-tax (gross-pay uint) (allowances uint))
    (let
        (
            (taxable-income (if (> gross-pay (* allowances u100)) 
                                (- gross-pay (* allowances u100))
                                u0))
            (tax-amount (/ (* taxable-income federal-tax-rate) u10000))
        )
        (ok tax-amount)
    )
)

;; Calculate FICA (Social Security + Medicare)
(define-read-only (calculate-fica (gross-pay uint))
    (let
        (
            (ss-tax (/ (* gross-pay social-security-rate) u10000))
            (medicare-tax (/ (* gross-pay medicare-rate) u10000))
        )
        (ok (+ ss-tax medicare-tax))
    )
)

;; Calculate state tax
(define-read-only (calculate-state-tax (gross-pay uint))
    (ok (/ (* gross-pay state-tax-rate) u10000))
)

;; Public functions

;; Register an employer
(define-public (register-employer 
    (company-name (string-ascii 128))
    (ein (string-ascii 64))
)
    (let
        (
            (employer tx-sender)
        )
        (asserts! (is-none (map-get? employers { employer: employer })) err-already-exists)
        (ok (map-set employers
            { employer: employer }
            {
                company-name: company-name,
                ein: ein,
                registered-at: block-height,
                active-employees: u0,
                total-payroll-ytd: u0
            }
        ))
    )
)

;; Register a new employee
(define-public (register-employee
    (employee-hash (buff 32))
    (employment-type uint)
    (hourly-rate uint)
    (annual-salary uint)
    (withholding-allowances uint)
    (state-code (string-ascii 2))
)
    (let
        (
            (employer tx-sender)
            (new-employee-id (+ (var-get employee-nonce) u1))
            (employer-data (unwrap! (map-get? employers { employer: employer }) err-unauthorized))
        )
        (asserts! (or (is-eq employment-type employment-hourly) 
                      (is-eq employment-type employment-salaried)) err-invalid-params)
        
        (map-set employees
            { employee-id: new-employee-id }
            {
                employee-hash: employee-hash,
                employer: employer,
                employment-type: employment-type,
                hourly-rate: hourly-rate,
                annual-salary: annual-salary,
                status: status-active,
                withholding-allowances: withholding-allowances,
                state-code: state-code,
                hired-date: block-height,
                ytd-gross: u0,
                ytd-federal-tax: u0,
                ytd-state-tax: u0,
                ytd-fica: u0
            }
        )
        
        ;; Update employer active employee count
        (map-set employers
            { employer: employer }
            (merge employer-data { active-employees: (+ (get active-employees employer-data) u1) })
        )
        
        (var-set employee-nonce new-employee-id)
        (ok new-employee-id)
    )
)

;; Update employee status
(define-public (update-employee-status (employee-id uint) (new-status uint))
    (let
        (
            (employee (unwrap! (map-get? employees { employee-id: employee-id }) err-not-found))
            (employer tx-sender)
        )
        (asserts! (is-eq employer (get employer employee)) err-unauthorized)
        (asserts! (<= new-status status-on-leave) err-invalid-params)
        
        (ok (map-set employees
            { employee-id: employee-id }
            (merge employee { status: new-status })
        ))
    )
)

;; Add employee deduction
(define-public (add-employee-deduction
    (employee-id uint)
    (deduction-type (string-ascii 64))
    (amount-per-period uint)
    (is-percentage bool)
)
    (let
        (
            (employee (unwrap! (map-get? employees { employee-id: employee-id }) err-not-found))
            (employer tx-sender)
        )
        (asserts! (is-eq employer (get employer employee)) err-unauthorized)
        
        (ok (map-set employee-deductions
            { employee-id: employee-id, deduction-type: deduction-type }
            {
                amount-per-period: amount-per-period,
                is-percentage: is-percentage,
                is-active: true
            }
        ))
    )
)

;; Process individual employee payment
(define-public (process-employee-payment
    (employee-id uint)
    (regular-hours uint)
    (overtime-hours uint)
    (run-id uint)
)
    (let
        (
            (employee (unwrap! (map-get? employees { employee-id: employee-id }) err-not-found))
            (employer tx-sender)
            (new-stub-id (+ (var-get pay-stub-nonce) u1))
            (gross-pay (if (is-eq (get employment-type employee) employment-hourly)
                          (unwrap! (calculate-hourly-gross (get hourly-rate employee) regular-hours overtime-hours) err-invalid-params)
                          (/ (get annual-salary employee) u26))) ;; Biweekly salary
            (federal-tax (unwrap! (calculate-federal-tax gross-pay (get withholding-allowances employee)) err-invalid-params))
            (state-tax (unwrap! (calculate-state-tax gross-pay) err-invalid-params))
            (fica-tax (unwrap! (calculate-fica gross-pay) err-invalid-params))
            (total-taxes (+ (+ federal-tax state-tax) fica-tax))
            (net-pay (- gross-pay total-taxes))
        )
        (asserts! (is-eq employer (get employer employee)) err-unauthorized)
        (asserts! (is-eq (get status employee) status-active) err-inactive-employee)
        
        ;; Create pay stub
        (map-set pay-stubs
            { stub-id: new-stub-id }
            {
                employee-id: employee-id,
                run-id: run-id,
                regular-hours: regular-hours,
                overtime-hours: overtime-hours,
                gross-pay: gross-pay,
                federal-tax: federal-tax,
                state-tax: state-tax,
                social-security: (/ (* gross-pay social-security-rate) u10000),
                medicare: (/ (* gross-pay medicare-rate) u10000),
                deductions: u0,
                net-pay: net-pay,
                pay-date: block-height
            }
        )
        
        ;; Update employee YTD totals
        (map-set employees
            { employee-id: employee-id }
            (merge employee {
                ytd-gross: (+ (get ytd-gross employee) gross-pay),
                ytd-federal-tax: (+ (get ytd-federal-tax employee) federal-tax),
                ytd-state-tax: (+ (get ytd-state-tax employee) state-tax),
                ytd-fica: (+ (get ytd-fica employee) fica-tax)
            })
        )
        
        (var-set pay-stub-nonce new-stub-id)
        (ok new-stub-id)
    )
)

;; Execute payroll run
(define-public (execute-payroll-run
    (pay-period-start uint)
    (pay-period-end uint)
    (pay-date uint)
)
    (let
        (
            (employer tx-sender)
            (new-run-id (+ (var-get payroll-run-nonce) u1))
            (employer-data (unwrap! (map-get? employers { employer: employer }) err-unauthorized))
        )
        (map-set payroll-runs
            { run-id: new-run-id }
            {
                employer: employer,
                pay-period-start: pay-period-start,
                pay-period-end: pay-period-end,
                pay-date: pay-date,
                total-gross: u0,
                total-net: u0,
                total-taxes: u0,
                employee-count: u0,
                executed-at: block-height
            }
        )
        
        (var-set payroll-run-nonce new-run-id)
        (ok new-run-id)
    )
)

;; Record tax deposit
(define-public (record-tax-deposit
    (quarter uint)
    (year uint)
    (federal-amount uint)
    (state-amount uint)
    (fica-amount uint)
)
    (let
        (
            (employer tx-sender)
            (deposit-id (+ u1 (var-get payroll-run-nonce)))
        )
        (asserts! (is-some (map-get? employers { employer: employer })) err-unauthorized)
        
        (ok (map-set tax-deposits
            { deposit-id: deposit-id }
            {
                employer: employer,
                quarter: quarter,
                year: year,
                federal-amount: federal-amount,
                state-amount: state-amount,
                fica-amount: fica-amount,
                deposited-at: block-height
            }
        ))
    )
)

