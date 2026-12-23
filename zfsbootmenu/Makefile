REF ?= refs/tags/v3.1.0
TAG ?= 20260101
# Digest of ghcr.io/zbm-dev/zbm-builder:$(TAG), so the builder cannot change under the tag.
DIGEST ?= sha256:b4e78bd7019054268ec833ac22b154fb157aa5c7e49ce77aab288ab61a0844b4

# Extra arguments for build-init.sh in the builder, e.g. -e YQ_EXPRESSION to
# change config.yaml for a test build.
ZBM_EXTRA ?=

# Patched clevis (latchset/tang#159), built into the EFI image. jose is Void's.
# See docs/decisions/0001-tang-159-flipped-y.md.
CLEVIS_REPO ?= https://github.com/0rg4n1z4t10n/clevis
CLEVIS_REF ?= d33363a7000cad5ff0349c608ffc77ff9a012c32

build: build/vmlinuz.EFI
.PHONY: build

clean:
	git clean -Xdf -- .
.PHONY: clean

zbm-builder.sh:
	curl -fLO --output-dir '$(dir $@)' 'https://github.com/zbm-dev/zfsbootmenu/raw/$(REF)/$@'
	chmod +x $@

dracut.conf.d/recovery.conf:
	curl -fLO --output-dir '$(dir $@)' 'https://github.com/zbm-dev/zfsbootmenu/raw/$(REF)/etc/zfsbootmenu/recovery.conf.d/$(@:dracut.conf.d/%=%)'

dracut.conf.d/common.conf:
	curl -fLO --output-dir '$(dir $@)' 'https://github.com/zbm-dev/zfsbootmenu/raw/$(REF)/etc/zfsbootmenu/release.conf.d/$(@:dracut.conf.d/%=%)'

src/clevis.tar.gz:
	mkdir -p '$(dir $@)'
	curl -fL -o '$@' '$(CLEVIS_REPO)/archive/$(CLEVIS_REF).tar.gz'

dracut.conf.d/%.conf:
	curl -fLO --output-dir '$(dir $@)' 'https://github.com/zbm-dev/zfsbootmenu/raw/$(REF)/etc/zfsbootmenu/$@'

build/vmlinuz.EFI: dracut.conf.d/common.conf dracut.conf.d/omit-drivers.conf dracut.conf.d/recovery.conf dracut.conf.d/zfsbootmenu.conf zbm-builder.sh src/clevis.tar.gz
	# The builder installs packages from Void's mirrors, which sometimes miss a
	# file for a while: try three times.
	for TRY in 1 2 3; do ./zbm-builder.sh $(foreach _,$(notdir $(wildcard ../clevis/zfs/*)),-O '--volume=../clevis/zfs/$_:/usr/bin/clevis-zfs-$_:ro') -O '--volume=$(CURDIR)/src:/src:ro' -i 'ghcr.io/zbm-dev/zbm-builder:$(TAG)@$(DIGEST)' -- -p 'clevis' -p 'dialog' $(ZBM_EXTRA) && exit 0; echo "zbm-builder failed (try $$TRY of 3)" 1>&2; sleep 60; done; exit 1
