# Bootstrap values. No secrets here (billing account ID and e-mail are identifiers, not credentials).
project_id         = "ci-karim-assimov-5235"
region             = "europe-west1"
resource_prefix    = "ci-karim-assimov-5235"
github_repository  = "Lin-12-01/canteen-menu-platform" # <- change if your repo has another name
billing_account_id = "019BDB-611EF6-4DB4DF"            # <- Billing -> Account management
monthly_budget_usd = 15                                # variant: monthly_budget_usd
budget_currency    = "USD"                             # must match the billing account currency
alert_email        = "karim.assimo@narxoz.kz"          # <- your e-mail
