REF ?= refs/tags/v3.1.0
TAG ?= 20260101

# Extra arguments for build-init.sh in the builder, e.g. -e YQ_EXPRESSION to
# change config.yaml for a test build.
ZBM_EXTRA ?=

# Patched jose and clevis (latchset/tang#159), built into the EFI image.
JOSE_REPO ?= https://github.com/0rg4n1z4t10n/jose
JOSE_REF ?= 7b530be3e3c1a6f321e5e8f3184ad90858f28a05
CLEVIS_REPO ?= https://github.com/0rg4n1z4t10n/clevis
CLEVIS_REF ?= 4a2a5f7205c426f508fef30b9a2a8b1515eae321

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

src/jose.tar.gz:
	mkdir -p '$(dir $@)'
	curl -fL -o '$@' '$(JOSE_REPO)/archive/$(JOSE_REF).tar.gz'

src/clevis.tar.gz:
	mkdir -p '$(dir $@)'
	curl -fL -o '$@' '$(CLEVIS_REPO)/archive/$(CLEVIS_REF).tar.gz'

dracut.conf.d/%.conf:
	curl -fLO --output-dir '$(dir $@)' 'https://github.com/zbm-dev/zfsbootmenu/raw/$(REF)/etc/zfsbootmenu/$@'

build/vmlinuz.EFI: dracut.conf.d/common.conf dracut.conf.d/omit-drivers.conf dracut.conf.d/recovery.conf dracut.conf.d/zfsbootmenu.conf zbm-builder.sh src/jose.tar.gz src/clevis.tar.gz
	./zbm-builder.sh $(foreach _,$(notdir $(wildcard ../clevis/zfs/*)),-O '--volume=../clevis/zfs/$_:/usr/bin/clevis-zfs-$_:ro') -O '--volume=$(CURDIR)/src:/src:ro' -i 'ghcr.io/zbm-dev/zbm-builder:$(TAG)' -- -p 'clevis' -p 'dialog' $(ZBM_EXTRA)
