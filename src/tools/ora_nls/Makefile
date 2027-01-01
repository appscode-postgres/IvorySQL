#-------------------------------------------------------------------------
#
# Makefile for src/tools/ora_nls
#
# "make update-ora-nls" makes src/backend/utils/adt/ora_nls_data.c again.  See
# the README.  The build of the server doesn't need this.
#
# src/tools/ora_nls/Makefile
#
#-------------------------------------------------------------------------

subdir = src/tools/ora_nls
top_builddir = ../../..
include $(top_builddir)/src/Makefile.global

CLDR_VERSION = 49.1.0
CLDR_URL = https://registry.npmjs.org
CLDR_PACKAGES = core dates-full numbers-full

# By default, do nothing.
all:

# SHA-256 of cldr-PACKAGE-VERSION.tgz
CLDR_SUM_core = d8448a6546c57fc542cd46e67fc29c4b6cd6864395d58b4b353d9f72f22415bc
CLDR_SUM_dates-full = 932dede2fac716d900a5fb9ac3ebb281b6b778e43243f84ddf54b04312e6f632
CLDR_SUM_numbers-full = c2452ab706e6d0c6dca024732d94fbf66ac04d2109e8c2aa0baf1bc1eab5c3ae

CLDR_ARCHIVES = $(CLDR_PACKAGES:%=cldr-%-$(CLDR_VERSION).tgz)

update-ora-nls: generate-ora_nls_data.pl ora_names.txt cldr/stamp-$(CLDR_VERSION)
	$(PERL) $< --cldr cldr --names $(srcdir)/ora_names.txt --output $(top_srcdir)/src/backend/utils/adt/ora_nls_data.c

# The data of the Unicode CLDR in JSON.  Each package is unpacked into a
# directory of its own, after a check that it is the one we expect.
cldr/stamp-$(CLDR_VERSION): $(CLDR_ARCHIVES)
	rm -rf cldr
	$(foreach p,$(CLDR_PACKAGES),$(PERL) -MDigest::SHA -e 'my $$sum = Digest::SHA->new(256)->addfile($$ARGV[0], "b")->hexdigest; die "$$ARGV[0] has the wrong SHA-256 sum $$sum\n" if $$sum ne $$ARGV[1];' cldr-$(p)-$(CLDR_VERSION).tgz "$(CLDR_SUM_$(p))" &&) true
	for p in $(CLDR_PACKAGES); do \
	  mkdir -p cldr/$$p && \
	  tar -xzf cldr-$$p-$(CLDR_VERSION).tgz -C cldr/$$p --strip-components=1 || exit 1; \
	done
	touch $@

$(CLDR_ARCHIVES): cldr-%-$(CLDR_VERSION).tgz:
	$(DOWNLOAD) $(CLDR_URL)/cldr-$*/-/$@

clean distclean:
	rm -rf cldr $(CLDR_ARCHIVES)

.PHONY: all update-ora-nls clean distclean
