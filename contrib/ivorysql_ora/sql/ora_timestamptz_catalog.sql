--
-- The values of TIMESTAMP WITH TIME ZONE are not moments as those of timestamptz
-- and TIMESTAMP WITH LOCAL TIME ZONE, but contain one.  A function for one of these
-- types must never get a value of another.  So nothing in the catalog may take
-- them without a conversion.
--

SELECT typlen, typbyval, typalign FROM pg_type WHERE oid = 'sys.oratimestamptz'::regtype;

-- casts without a function
SELECT castsource::regtype, casttarget::regtype FROM pg_cast
  WHERE castmethod = 'b' AND
    ('sys.oratimestamptz'::regtype IN (castsource, casttarget) OR
     'sys._oratimestamptz'::regtype IN (castsource, casttarget));

-- The functions of PostgreSQL don't know the type.  What is left doesn't look at
-- the values.
SELECT p.oid::regprocedure, p.prosrc
  FROM pg_proc p JOIN pg_language l ON l.oid = p.prolang
  WHERE l.lanname = 'internal' AND
    'sys.oratimestamptz'::regtype = ANY (p.proargtypes::oid[] || p.prorettype ||
                                         coalesce(p.proallargtypes, '{}'))
  ORDER BY p.oid::regprocedure::text COLLATE "C";

-- Functions in C with the same code for this type and for another one.  These look
-- up the type of their argument.
CREATE VIEW c_arguments AS
  SELECT p.oid, p.prosrc, p.probin, a.place, a.type
    FROM pg_proc p JOIN pg_language l ON l.oid = p.prolang,
      LATERAL (SELECT 0 AS place, p.prorettype AS type
               UNION ALL
               SELECT u.place::int, u.type
                 FROM unnest(p.proargtypes::oid[]) WITH ORDINALITY u(type, place)) a
    WHERE l.lanname = 'c';
SELECT DISTINCT a.oid::regprocedure::text COLLATE "C" AS function, a.prosrc
  FROM c_arguments a JOIN c_arguments b
    ON b.prosrc = a.prosrc AND b.probin = a.probin AND b.place = a.place
  WHERE a.type = 'sys.oratimestamptz'::regtype AND b.type <> a.type
  ORDER BY 1;
DROP VIEW c_arguments;

-- Operators must have a function of the same types.
SELECT o.oid::regoperator
  FROM pg_operator o JOIN pg_proc p ON p.oid = o.oprcode
  WHERE 'sys.oratimestamptz'::regtype IN (o.oprleft, o.oprright, o.oprresult) AND
    (o.oprleft <> p.proargtypes[0] OR o.oprright <> p.proargtypes[1] OR
     o.oprresult <> p.prorettype);

-- Support functions of operator classes: those for all types, and those with this
-- type.  Number 4 of btree would allow deduplication, which would mix values with
-- different time zones.
SELECT am.amname, ap.amprocnum, ap.amproc::regproc,
    ap.amproclefttype::regtype, ap.amprocrighttype::regtype
  FROM pg_amproc ap JOIN pg_opfamily f ON f.oid = ap.amprocfamily
    JOIN pg_am am ON am.oid = f.opfmethod
  WHERE 'sys.oratimestamptz'::regtype IN (ap.amproclefttype, ap.amprocrighttype)
  ORDER BY am.amname, ap.amprocnum, ap.amproclefttype, ap.amprocrighttype;

-- Operators of an index compare exactly the types that they are for.
SELECT ao.amopopr::regoperator
  FROM pg_amop ao JOIN pg_operator o ON o.oid = ao.amopopr
  WHERE 'sys.oratimestamptz'::regtype IN (ao.amoplefttype, ao.amoprighttype) AND
    (ao.amoplefttype <> o.oprleft OR ao.amoprighttype <> o.oprright);

-- Aggregates with a state of this type need functions for it.
SELECT a.aggfnoid::regprocedure, a.aggtransfn, a.aggtranstype::regtype, a.aggcombinefn
  FROM pg_aggregate a JOIN pg_proc p ON p.oid = a.aggfnoid
  WHERE 'sys.oratimestamptz'::regtype = ANY (p.proargtypes::oid[] || p.prorettype || a.aggtranstype)
  ORDER BY 1;

-- Ranges, and other types over this one
SELECT rngtypid::regtype FROM pg_range WHERE rngsubtype = 'sys.oratimestamptz'::regtype;

-- All regions of the time zone data have a number.
SELECT name FROM pg_timezone_names
  WHERE name NOT LIKE 'posix%' AND name NOT IN ('Factory', 'localtime') AND
    sys._extract_timezone('timezone_region', from_tz(TIMESTAMP '2026-01-01 00:00:00', name)) <> name;

-- What takes a DATE or TIMESTAMP together with this type depends on the time zone
-- of the session.
SELECT p.oid::regprocedure FROM pg_proc p
  WHERE 'sys.oratimestamptz'::regtype = ANY (p.proargtypes::oid[] || p.prorettype) AND
    (p.proargtypes::oid[] || p.prorettype) && ARRAY['sys.oradate', 'sys.oratimestamp']::regtype[]::oid[] AND
    p.provolatile = 'i'
  ORDER BY p.oid::regprocedure::text COLLATE "C";
