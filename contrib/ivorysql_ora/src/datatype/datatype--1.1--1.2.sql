/* CHAR keeps its blanks when it is converted to another string type */

CREATE OR REPLACE FUNCTION sys.text(sys.oracharchar) RETURNS pg_catalog.text
AS 'MODULE_PATHNAME','orachar_text'
LANGUAGE C
PARALLEL SAFE
STRICT
IMMUTABLE;

CREATE OR REPLACE FUNCTION sys.orachar_oravarchar(sys.oracharchar) RETURNS sys.oravarcharchar
AS 'MODULE_PATHNAME','orachar_text'
LANGUAGE C
PARALLEL SAFE
STRICT
IMMUTABLE;

CREATE OR REPLACE FUNCTION sys.orachar_oravarcharbyte(sys.oracharchar) RETURNS sys.oravarcharbyte
AS 'MODULE_PATHNAME','orachar_text'
LANGUAGE C
PARALLEL SAFE
STRICT
IMMUTABLE;

CREATE OR REPLACE FUNCTION sys.text(sys.oracharbyte) RETURNS pg_catalog.text
AS 'MODULE_PATHNAME','orachar_text'
LANGUAGE C
PARALLEL SAFE
STRICT
IMMUTABLE;

CREATE OR REPLACE FUNCTION sys.orachar_oravarchar(sys.oracharbyte) RETURNS sys.oravarcharchar
AS 'MODULE_PATHNAME','orachar_text'
LANGUAGE C
PARALLEL SAFE
STRICT
IMMUTABLE;

CREATE OR REPLACE FUNCTION sys.orachar_oravarcharbyte(sys.oracharbyte) RETURNS sys.oravarcharbyte
AS 'MODULE_PATHNAME','orachar_text'
LANGUAGE C
PARALLEL SAFE
STRICT
IMMUTABLE;
