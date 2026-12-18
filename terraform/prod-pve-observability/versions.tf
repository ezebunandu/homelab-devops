terraform {
  required_version = "= 1.15.9"

  required_providers {
    vault = {
      source  = "hashicorp/vault"
      version = "= 4.8.0"
    }
    null = {
      source  = "hashicorp/null"
      version = "= 3.2.4"
    }
  }
}
