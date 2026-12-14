# Security policy

## Report a vulnerability

Please [report vulnerabilities privately on GitHub][report] or email me
at <randy@heroictek.com>. Keep the details out of public issues, pull
requests and discussions while I investigate.

Include the commit or release, your Elixir and Erlang/OTP versions, what
the issue allows someone to do and the smallest example you can safely
share. For a decoder issue, include the format, limits and input size.
If it takes a large input to reproduce, please send a short script that
builds it. Remove credentials, private messages and production data.

[report]: https://github.com/beardedeagle/itc_ex/security/advisories/new

## What happens next

I'll reply privately, check which versions are affected and work out how
someone could exploit the issue and what damage it could cause. Please
coordinate disclosure with me while I reproduce it and test a fix.
I'll share any steps you can take to protect your application and agree
with you on how you'd like to be credited before I publish an advisory.

## Supported versions

Please report issues you find in a release or on `main`. Include the
version or commit you tested. The [runtime matrix](../README.md#testing)
lists the Elixir and Erlang/OTP versions we test in CI.

## Security boundaries

Please report inputs that bypass decoding limits, break canonical encoding,
crash a decoder or produce incorrect causal comparisons. Include the steps
that led to the stamp if the problem involves ownership. Also report
exposed credentials, compromised release artifacts or failures in the
[package verification process](../DISTRIBUTION.md).

Your application needs to authenticate peers, prevent rollback of saved
stamps and make sure two writers can't use the same id. For untrusted data,
set byte, node, depth and counter limits. Limit the number of stamps you
decode at once, too. See [wire formats](../README.md#wire-formats) for
the defaults.
