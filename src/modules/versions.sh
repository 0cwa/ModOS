#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later
# Copyright (C) 2024-2026 PixeneOS contributors

# Signed ZIP defaults accept caller overrides. microG follows the pinned helper lock.
VERSION[ALTERINSTALLER]="${VERSION[ALTERINSTALLER]:-2.4}"
VERSION[MICROG]="v0.3.19.252432" # reviewed helper lock; Renovate proposes releases
VERSION[BCR]="${VERSION[BCR]:-3.12}"
VERSION[CUSTOTA]="${VERSION[CUSTOTA]:-6.13}"
VERSION[MSD]="${VERSION[MSD]:-2.9}"
VERSION[OEMUNLOCKONBOOT]="${VERSION[OEMUNLOCKONBOOT]:-1.4}"
