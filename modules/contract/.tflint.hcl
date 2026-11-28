plugin "terraform" {
  enabled = true
  preset  = "recommended"
}

# The contract only declares inputs and outputs; the cloud modules use them.
rule "terraform_unused_declarations" {
  enabled = false
}
