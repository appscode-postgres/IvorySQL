#-------------------------------------------------------------------------
#
# Makefile for src/tools/ora_nls
#
# "make update-ora-nls" makes src/backend/utils/adt/ora_nls_data.c again, and
# "make update-nls-han" the orders of ideographs in contrib/ivorysql_ora.  See the
# README.  The build of the server doesn't need this.
#
# src/tools/ora_nls/Makefile
#
#-------------------------------------------------------------------------

subdir = src/tools/ora_nls
top_builddir = ../../..
include $(top_builddir)/src/Makefile.global

CLDR_VERSION = 49.1.0
CLDR_URL = https://registry.npmjs.org
CLDR_PACKAGES = core dates-full numbers-full cal-buddhist-full cal-ethiopic-full \
	cal-islamic-full cal-japanese-full cal-persian-full cal-roc-full

# By default, do nothing.
all:

# SHA-256 of cldr-PACKAGE-VERSION.tgz
CLDR_SUM_core = d8448a6546c57fc542cd46e67fc29c4b6cd6864395d58b4b353d9f72f22415bc
CLDR_SUM_cal-buddhist-full = 39e83188e38a20ccbeb464b99148026f1345b21362908846210ea5284681f364
CLDR_SUM_cal-ethiopic-full = d67a227c890c3f23f548de057f055595f692387db6c2adcee157f5cbd12193c4
CLDR_SUM_cal-islamic-full = c6091c04aa8f8ce3156d107ebee171dbc02e87d9b2ca3d6761ad37d313c96b04
CLDR_SUM_cal-japanese-full = eb61ea49ebf879d5ab35e8e452c42a80f360506c4e202ec3e9af2bea8127a2f9
CLDR_SUM_cal-persian-full = 936b528a3d83c84e892b5023a0cc7f22407abc12ef7634f4fbdcaf367beb0dbf
CLDR_SUM_cal-roc-full = 498e3b6df92182e6c76ec9f4f162a32ed068f6c78b3774261cff13c7dcf70aad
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

# The collations of the CLDR, which aren't in these packages
HAN_VERSION = 49.1
HAN_URL = https://raw.githubusercontent.com/unicode-org/cldr/release-49-1/common
HAN_FILES = FractionalUCA.txt ja.xml ko.xml zh.xml

# SHA-256
HAN_SUM_FractionalUCA.txt = 90549e48dc1dfdfcbb3b79dbf79c257c23eef87c9896b6c2119ba713cd849f4f
HAN_SUM_ja.xml = a43b2ca5956e2ce84b20d943af9b5ce07563ec8a3beb4176b2b3d386fa11ab04
HAN_SUM_ko.xml = d4c35933a28bd6712138e92528f4c6fe0e2d150b296dcaaa0fdde10c7ba8ca34
HAN_SUM_zh.xml = d5c6ed9528932cac2c81dbe1354422c9b9dce69c0b68cf26b85c2fccf8bae0de

update-nls-han: generate-nls_han_files.pl $(HAN_FILES:%=han/$(HAN_VERSION)/%)
	$(foreach f,$(HAN_FILES),$(PERL) -MDigest::SHA -e 'my $$sum = Digest::SHA->new(256)->addfile($$ARGV[0], "b")->hexdigest; die "$$ARGV[0] has the wrong SHA-256 sum $$sum\n" if $$sum ne $$ARGV[1];' han/$(HAN_VERSION)/$(f) "$(HAN_SUM_$(f))" &&) true
	$(PERL) $< --version $(HAN_VERSION) --cldr han/$(HAN_VERSION) --output $(top_srcdir)/contrib/ivorysql_ora/src/builtin_functions

han/$(HAN_VERSION)/%.txt:
	@$(MKDIR_P) $(@D)
	$(DOWNLOAD) $(HAN_URL)/uca/$(@F)

han/$(HAN_VERSION)/%.xml:
	@$(MKDIR_P) $(@D)
	$(DOWNLOAD) $(HAN_URL)/collation/$(@F)

clean distclean:
	rm -rf cldr han $(CLDR_ARCHIVES)

.PHONY: all update-ora-nls update-nls-han clean distclean
