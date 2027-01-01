/*-------------------------------------------------------------------------------
 * Copyright 2025 IvorySQL Global Development Team
 * 
 * Licensed under the Apache License, Version 2.0 (the "License");
 * you may not use this file except in compliance with the License.
 * You may obtain a copy of the License at
 * 
 *     http://www.apache.org/licenses/LICENSE-2.0
 * 
 * Unless required by applicable law or agreed to in writing, software
 * distributed under the License is distributed on an "AS IS" BASIS,
 * WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
 * See the License for the specific language governing permissions and
 * limitations under the License.
 *
 * File: ora_xml_functions.c
 *
 * Abstract:
 * 		This file implements the C functions that support the XML SQL functions
 *
 * Copyright (c) 2023-2026, IvorySQL Global Development Team
 *
 * Identification:
 *		contrib/ivorysql_ora/src/xml_functions/ora_xml_functions.c
 *
 *-------------------------------------------------------------------------------
 */
#include "postgres.h"

#include <ctype.h>

#include "fmgr.h"
#include "lib/stringinfo.h"
#include "mb/pg_wchar.h"
#include "miscadmin.h"
#include "nodes/pg_list.h"
#include "utils/builtins.h"
#include "utils/ora_errnum.h"
#include "utils/xml.h"

#include "../include/ivorysql_ora.h"

#ifdef USE_LIBXML
#include <libxml/parser.h>
#include <libxml/tree.h>
#include <libxml/xmlerror.h>
#include <libxml/xmlversion.h>
#include <libxml/xpath.h>
#include <libxml/xpathInternals.h>
#endif

#define NO_XML_SUPPORT() \
	ereport(ERROR, \
			(errcode(ERRCODE_FEATURE_NOT_SUPPORTED), \
			 errmsg("unsupported XML feature"), \
			 errdetail("This functionality requires the server to be built with libxml support."), \
			 errhint("You need to rebuild PostgreSQL using %s.", "--with-libxml")))

PG_FUNCTION_INFO_V1(ivy_xmltype_in);
PG_FUNCTION_INFO_V1(ivy_xmltype_out);

PG_FUNCTION_INFO_V1(ivy_existsnode);
PG_FUNCTION_INFO_V1(ivy_existsnode2);
PG_FUNCTION_INFO_V1(ivy_extractvalue);
PG_FUNCTION_INFO_V1(ivy_extractvalue2);
PG_FUNCTION_INFO_V1(ivy_extract);
PG_FUNCTION_INFO_V1(ivy_extract2);
PG_FUNCTION_INFO_V1(ivy_deletexml);
PG_FUNCTION_INFO_V1(ivy_deletexml2);
PG_FUNCTION_INFO_V1(ivy_appendchildxml);
PG_FUNCTION_INFO_V1(ivy_appendchildxml2);
PG_FUNCTION_INFO_V1(ivy_insertxmlbefore);
PG_FUNCTION_INFO_V1(ivy_insertxmlbefore2);
PG_FUNCTION_INFO_V1(ivy_insertxmlafter);
PG_FUNCTION_INFO_V1(ivy_insertxmlafter2);
PG_FUNCTION_INFO_V1(ivy_insertchildxml);
PG_FUNCTION_INFO_V1(ivy_insertchildxml2);
PG_FUNCTION_INFO_V1(ivy_insertchildxmlbefore);
PG_FUNCTION_INFO_V1(ivy_insertchildxmlbefore2);
PG_FUNCTION_INFO_V1(ivy_insertchildxmlafter);
PG_FUNCTION_INFO_V1(ivy_insertchildxmlafter2);
PG_FUNCTION_INFO_V1(ivy_xmlisvalid);
PG_FUNCTION_INFO_V1(ivy_xmltype_createxml);
PG_FUNCTION_INFO_V1(ivy_xmltype_getstringval);
PG_FUNCTION_INFO_V1(ivy_xmltype_getnumberval);
PG_FUNCTION_INFO_V1(ivy_xmltype_isfragment);
PG_FUNCTION_INFO_V1(ivy_xmltype_getrootelement);

/* Where a function puts new nodes, seen from those that it selects */
typedef enum XmlPlace
{
	XML_PLACE_CHILD,
	XML_PLACE_BEFORE,
	XML_PLACE_AFTER,
} XmlPlace;

#ifdef USE_LIBXML

/*
 * What a function has got from libxml.  All of it is here, so that
 * xml_work_end() can free it, also after an error.
 */
typedef struct XmlWork
{
	PgXmlErrorContext *errcxt;
	xmlDocPtr	doc;			/* the XML that the function works on */
	xmlDocPtr	new_doc;		/* the XML to insert */
	xmlXPathContextPtr xpathctx;
	xmlXPathCompExprPtr xpathcomp;
	xmlXPathObjectPtr xpathobj;
	xmlNodePtr	node;			/* a node that isn't in a document */
	xmlBufferPtr buf;
	xmlChar    *str;
} XmlWork;

/*
 * Start to use libxml, with the handlers of the core for errors and for
 * external entities.  This must be followed by PG_TRY and, in any case, by
 * xml_work_end().
 */
static XmlWork *
xml_work_begin(void)
{
	XmlWork    *work = palloc0_object(XmlWork);

	work->errcxt = pg_xml_init(PG_XML_STRICTNESS_LEGACY);
	return work;
}

static void
free_xpath(XmlWork *work)
{
	/* the object can refer to nodes of the document, so it goes first */
	if (work->xpathobj != NULL)
		xmlXPathFreeObject(work->xpathobj);
	work->xpathobj = NULL;
	if (work->xpathcomp != NULL)
		xmlXPathFreeCompExpr(work->xpathcomp);
	work->xpathcomp = NULL;
	if (work->xpathctx != NULL)
		xmlXPathFreeContext(work->xpathctx);
	work->xpathctx = NULL;
}

static void
xml_work_end(XmlWork *work, bool is_error)
{
	free_xpath(work);
	if (work->str != NULL)
		xmlFree(work->str);
	if (work->buf != NULL)
		xmlBufferFree(work->buf);
	if (work->node != NULL)
		xmlFreeNode(work->node);
	if (work->new_doc != NULL)
		xmlFreeDoc(work->new_doc);
	if (work->doc != NULL)
		xmlFreeDoc(work->doc);
	pg_xml_done(work->errcxt, is_error);
	pfree(work);
}

/* libxml works with UTF-8 */
static char *
text_to_utf8(const text *value)
{
	char	   *str = text_to_cstring(value);

	return pg_server_to_any(str, strlen(str), PG_UTF8);
}

/*
 * Parse XML.  Returns NULL if it isn't a document.
 *
 * A fragment, such as the result of EXTRACT or XMLAGG, can have several root
 * elements, and text beside them.  If it is allowed, they all become children
 * of the document.
 *
 * All functions here must use this, between xml_work_begin() and
 * xml_work_end().  The value has the encoding of the database, whatever its
 * declaration says.  Entities that the document declares itself are replaced by
 * their text, because the nodes can get into another document.  External ones
 * are not loaded, see xmlPgEntityLoader() in xml.c.
 */
static xmlDocPtr
parse_xml(const text *value, bool fragment_ok)
{
	char	   *str = text_to_utf8(value);
	xmlDocPtr	doc;
	xmlNodePtr	nodes = NULL;

	doc = xmlReadMemory(str, strlen(str), NULL, "UTF-8",
						XML_PARSE_NOENT | XML_PARSE_NONET |
						XML_PARSE_NOBLANKS | XML_PARSE_IGNORE_ENC);
	if (doc != NULL || !fragment_ok || str[0] == '\0')
		return doc;

	/* This one has no DOCTYPE, and so no entities */
	doc = xmlNewDoc((const xmlChar *) "1.0");
	if (doc == NULL)
		return NULL;
	if (xmlParseBalancedChunkMemory(doc, NULL, NULL, 0, (const xmlChar *) str, &nodes) != 0 ||
		nodes == NULL)
	{
		xmlFreeNodeList(nodes);
		xmlFreeDoc(doc);
		return NULL;
	}
	xmlAddChildList((xmlNodePtr) doc, nodes);
	return doc;
}

static void
parse_document(XmlWork *work, const text *value)
{
	work->doc = parse_xml(value, true);
	if (work->doc == NULL)
		ereport(ERROR,
				(errcode(ERRCODE_INVALID_XML_DOCUMENT),
				 errmsg("could not parse XML document")));
}

static void
parse_new_node(XmlWork *work, const text *value)
{
	work->new_doc = parse_xml(value, false);
	if (work->new_doc == NULL)
		ereport(ERROR,
				(errcode(ERRCODE_INVALID_XML_DOCUMENT),
				 errmsg("could not parse XML new node")));
}

/*
 * Register the namespaces for an XPath expression, which are a list such as
 * xmlns:a="http://www.example.com/a" xmlns:b="http://www.example.com/b"
 */
static void
register_namespaces(XmlWork *work, char *list)
{
	char	   *p = list;

	for (;;)
	{
		char	   *prefix;
		char	   *equal;
		char	   *url;
		char	   *end = NULL;

		while (isspace((unsigned char) *p))
			p++;
		if (*p == '\0')
			return;

		prefix = p + strlen("xmlns:");
		if (strncmp(p, "xmlns:", strlen("xmlns:")) != 0 ||
			(equal = strpbrk(prefix, "= \t\r\n")) == NULL ||
			*equal != '=' || equal == prefix ||
			(equal[1] != '"' && equal[1] != '\''))
			equal = NULL;
		if (equal != NULL)
		{
			url = equal + 2;
			end = strchr(url, equal[1]);
			if (isspace((unsigned char) *url) ||
				(end != NULL && end[1] != '\0' && !isspace((unsigned char) end[1])))
				end = NULL;
		}
		if (end == NULL)
			ereport(ERROR,
					(errcode(ERRCODE_DATA_EXCEPTION),
					 errmsg("Invalid namespace")));

		*equal = '\0';
		*end = '\0';
		if (xmlXPathRegisterNs(work->xpathctx, (xmlChar *) prefix,
							   (xmlChar *) url) != 0)
			ereport(ERROR,
					(errcode(ERRCODE_DATA_EXCEPTION),
					 errmsg("unable to register NS with prefix=%s and url=%s",
							pg_any_to_server(prefix, strlen(prefix), PG_UTF8),
							pg_any_to_server(url, strlen(url), PG_UTF8))));
		p = end + 1;
	}
}

/*
 * Find the nodes of work->doc for an XPath expression.  Returns their number.
 * The array is in the order of the document and lives until free_xpath().
 */
static int
select_nodes(XmlWork *work, const text *xpath, const text *namespaces,
			 xmlNodePtr **nodes)
{
	free_xpath(work);

	if (VARSIZE_ANY_EXHDR(xpath) == 0)
		ereport(ERROR,
				(errcode(ERRCODE_DATA_EXCEPTION),
				 errmsg("empty XPath expression")));

	work->xpathctx = xmlXPathNewContext(work->doc);
	if (work->xpathctx == NULL)
		ereport(ERROR,
				(errcode(ERRCODE_OUT_OF_MEMORY),
				 errmsg("could not allocate XPath context")));
	work->xpathctx->node = (xmlNodePtr) work->doc;

	if (namespaces != NULL)
		register_namespaces(work, text_to_utf8(namespaces));

	work->xpathcomp = xmlXPathCompile((xmlChar *) text_to_utf8(xpath));
	if (work->xpathcomp == NULL)
		ereport(ERROR,
				(errcode(ERRCODE_INTERNAL_ERROR),
				 errmsg("invalid XPath expression")));

	work->xpathobj = xmlXPathCompiledEval(work->xpathcomp, work->xpathctx);
	if (work->xpathobj == NULL)
		ereport(ERROR,
				(errcode(ERRCODE_INTERNAL_ERROR),
				 errmsg("could not create XPath object")));
	if (work->xpathobj->type != XPATH_NODESET)
		ereport(ERROR,
				(errcode(ERRCODE_DATA_EXCEPTION),
				 errmsg("the XPath expression does not select nodes")));

	if (work->xpathobj->nodesetval == NULL)
		return 0;
	xmlXPathNodeSetSort(work->xpathobj->nodesetval);
	*nodes = work->xpathobj->nodesetval->nodeTab;
	return work->xpathobj->nodesetval->nodeNr;
}

/*
 * The same for a function that changes the document.  The caller can free the
 * nodes, if it begins with the last one: a node comes before those in it.
 */
static int
select_nodes_to_change(XmlWork *work, const text *xpath, const text *namespaces,
					   xmlNodePtr **nodes)
{
	xmlNodePtr *found;
	int			count = select_nodes(work, xpath, namespaces, &found);

	*nodes = palloc_array(xmlNodePtr, count + 1);
	for (int i = 0; i < count; i++)
	{
		/* These aren't nodes of the document, but belong to the result */
		if (found[i]->type == XML_NAMESPACE_DECL)
			ereport(ERROR,
					(errcode(ERRCODE_FEATURE_NOT_SUPPORTED),
					 errmsg("namespace declarations cannot be changed")));
		(*nodes)[i] = found[i];
	}
	free_xpath(work);
	return count;
}

static void
remove_node(xmlNodePtr node)
{
	xmlUnlinkNode(node);
	xmlFreeNode(node);
}

/*
 * Is there a reference to an entity that isn't declared?  That is allowed in a
 * document with an external DTD.
 */
static bool
has_entity_reference(xmlNodePtr node)
{
	check_stack_depth();

	if (node->type == XML_ENTITY_REF_NODE)
		return true;
	if (node->type != XML_ELEMENT_NODE)
		return false;
	for (xmlNodePtr child = node->children; child != NULL; child = child->next)
	{
		if (has_entity_reference(child))
			return true;
	}
	return false;
}

/*
 * Put copies of the new nodes into the document: all of work->new_doc except
 * for its DOCTYPE.
 */
static void
insert_new_nodes(XmlWork *work, xmlNodePtr target, XmlPlace place)
{
	for (xmlNodePtr child = work->new_doc->children; child != NULL; child = child->next)
	{
		xmlNodePtr	added;

		if (child->type == XML_DTD_NODE)
			continue;

		if (has_entity_reference(child))
			ereport(ERROR,
					(errcode(ERRCODE_INVALID_XML_DOCUMENT),
					 errmsg("could not parse XML new node"),
					 errdetail("It refers to an entity that is not declared.")));

		work->node = xmlDocCopyNode(child, work->doc, 1);
		if (work->node == NULL)
			ereport(ERROR,
					(errcode(ERRCODE_OUT_OF_MEMORY),
					 errmsg("could not copy node")));
		if (place == XML_PLACE_CHILD)
			added = xmlAddChild(target, work->node);
		else if (place == XML_PLACE_BEFORE)
			added = xmlAddPrevSibling(target, work->node);
		else
			added = target = xmlAddNextSibling(target, work->node);
		if (added == NULL)
			ereport(ERROR,
					(errcode(ERRCODE_OUT_OF_MEMORY),
					 errmsg("could not insert node")));
		work->node = NULL;
	}
}

/*
 * Escape characters in text that have special meanings in XML.
 */
static void
append_escaped(StringInfo buf, const char *str)
{
	for (const char *p = str; *p; p++)
	{
		switch (*p)
		{
			case '&':
				appendStringInfoString(buf, "&amp;");
				break;
			case '<':
				appendStringInfoString(buf, "&lt;");
				break;
			case '>':
				appendStringInfoString(buf, "&gt;");
				break;
			case '\r':
				appendStringInfoString(buf, "&#x0d;");
				break;
			default:
				appendStringInfoCharMacro(buf, *p);
				break;
		}
	}
}

/* The text in a node, or the value of an attribute */
static char *
node_content(XmlWork *work, xmlNodePtr node)
{
	char	   *result;

	work->str = xmlXPathCastNodeToString(node);
	if (work->str == NULL)
		ereport(ERROR,
				(errcode(ERRCODE_OUT_OF_MEMORY),
				 errmsg("could not get the content of a node")));
	result = pstrdup((char *) work->str);
	xmlFree(work->str);
	work->str = NULL;
	return pg_any_to_server(result, strlen(result), PG_UTF8);
}

/* Write a node and everything in it as XML */
static void
append_node(XmlWork *work, StringInfo buf, xmlNodePtr node)
{
	int			bytes;
	const char *xml;

	if (node->type == XML_ATTRIBUTE_NODE || node->type == XML_TEXT_NODE ||
		node->type == XML_NAMESPACE_DECL)
	{
		/* It stays XML, in which some characters are escaped */
		append_escaped(buf, node_content(work, node));
		return;
	}

	if (work->buf == NULL)
		work->buf = xmlBufferCreate();
	else
		xmlBufferEmpty(work->buf);
	if (work->buf == NULL)
		ereport(ERROR,
				(errcode(ERRCODE_OUT_OF_MEMORY),
				 errmsg("could not allocate xmlBuffer")));

	if (node->type == XML_DOCUMENT_NODE)
		bytes = xmlNodeDump(work->buf, NULL, node, 0, 1);
	else
	{
		/* A copy has the namespaces that the nodes around it declare */
		work->node = xmlCopyNode(node, 1);
		if (work->node == NULL)
			ereport(ERROR,
					(errcode(ERRCODE_OUT_OF_MEMORY),
					 errmsg("could not copy node")));
		bytes = xmlNodeDump(work->buf, NULL, work->node, 0, 1);
		xmlFreeNode(work->node);
		work->node = NULL;
	}
	if (bytes == -1)
		ereport(ERROR,
				(errcode(ERRCODE_OUT_OF_MEMORY),
				 errmsg("could not dump node")));

	xml = (const char *) xmlBufferContent(work->buf);
	appendStringInfoString(buf, pg_any_to_server(xml, xmlBufferLength(work->buf), PG_UTF8));
}

/* Make a value, without the newline at the end */
static xmltype *
make_xmltype(StringInfo buf)
{
	int			len = buf->len;

	if (len > 0 && buf->data[len - 1] == '\n')
		len--;
	return (xmltype *) cstring_to_text_with_len(buf->data, len);
}

static xmltype *
document_to_xmltype(XmlWork *work)
{
	StringInfoData buf;

	initStringInfo(&buf);
	append_node(work, &buf, (xmlNodePtr) work->doc);
	return make_xmltype(&buf);
}

static bool
has_element_child(xmlNodePtr node)
{
	if (node->type != XML_ELEMENT_NODE && node->type != XML_DOCUMENT_NODE)
		return false;
	for (xmlNodePtr child = node->children; child != NULL; child = child->next)
	{
		if (child->type == XML_ELEMENT_NODE)
			return true;
	}
	return false;
}

/*
 * Does the new node have the name that INSERTCHILDXML was called with?  This is
 * the name as it is written, with the prefix.
 */
static bool
has_name(xmlNodePtr node, const text *name)
{
	const char *actual = (const char *) node->name;

	if (node->ns != NULL && node->ns->prefix != NULL)
		actual = psprintf("%s:%s", (const char *) node->ns->prefix, actual);
	return strcmp(text_to_utf8(name), actual) == 0;
}

/*
 * APPENDCHILDXML, INSERTXMLBEFORE and INSERTXMLAFTER, and with a name also
 * INSERTCHILDXML
 */
static xmltype *
insert_xml(const text *data, const text *xpath, const text *name,
		   const text *new_node, const text *namespaces, XmlPlace place)
{
	XmlWork    *work = xml_work_begin();
	xmltype    *result;

	PG_TRY();
	{
		xmlNodePtr *nodes;
		int			count;

		parse_new_node(work, new_node);
		if (name != NULL &&
			!has_name(xmlDocGetRootElement(work->new_doc), name))
			ereport(ERROR,
					(errcode(ERRCODE_INTERNAL_ERROR),
					 errmsg("The document being inserted does not conform to specified child name")));
		parse_document(work, data);

		count = select_nodes_to_change(work, xpath, namespaces, &nodes);
		for (int i = count - 1; i >= 0; i--)
		{
			xmlNodePtr	target = nodes[i];

			CHECK_FOR_INTERRUPTS();

			if (target->type == XML_DOCUMENT_NODE)
			{
				/* A document has only one root element */
				if (place != XML_PLACE_CHILD)
					ereport(ERROR,
							(errcode(ERRCODE_DATA_EXCEPTION),
							 errmsg("Cannot insert node with xpath ='/'")));
				if (name == NULL)
					ereport(ERROR,
							(errcode(ERRCODE_DATA_EXCEPTION),
							 errmsg("Cannot append node with xpath ='/'")));
				target = xmlDocGetRootElement(work->doc);
			}

			if (place == XML_PLACE_CHILD
				? target->type != XML_ELEMENT_NODE
				: (target->type == XML_ATTRIBUTE_NODE ||
				   target->parent == NULL ||
				   target->parent->type != XML_ELEMENT_NODE))
				ereport(ERROR,
						(errcode(ERRCODE_INTERNAL_ERROR),
						 errmsg("invalid XPath expression"),
						 place == XML_PLACE_CHILD
						 ? errdetail("Nodes can only be inserted into an element.")
						 : errdetail("Nodes can only be inserted beside another node in an element.")));
			insert_new_nodes(work, target, place);
		}
		result = document_to_xmltype(work);
	}
	PG_CATCH();
	{
		xml_work_end(work, true);
		PG_RE_THROW();
	}
	PG_END_TRY();

	xml_work_end(work, false);
	return result;
}

/*
 * UPDATEXML for one node.  The value is NULL for an empty one.  If it is XML,
 * it is also in work->new_doc.
 */
static void
update_node(XmlWork *work, xmlNodePtr node, char *value)
{
	const xmlChar *content = (const xmlChar *) (value != NULL ? value : "");

	if (node->type == XML_ATTRIBUTE_NODE)
	{
		if (xmlSetNsProp(node->parent, ((xmlAttrPtr) node)->ns, node->name, content) == NULL)
			ereport(ERROR,
					(errcode(ERRCODE_OUT_OF_MEMORY),
					 errmsg("could not set an attribute")));
	}
	else if ((node->type == XML_TEXT_NODE || node->type == XML_CDATA_SECTION_NODE) &&
			 work->new_doc == NULL)
		xmlNodeSetContent(node, content);
	else if (node->type == XML_ELEMENT_NODE && value == NULL)
	{
		/* It loses its attributes, too */
		while (node->children != NULL)
			remove_node(node->children);
		while (node->properties != NULL)
			xmlRemoveProp(node->properties);
	}
	else if (node->type == XML_DOCUMENT_NODE)
		ereport(ERROR,
				(errcode(ERRCODE_INTERNAL_ERROR),
				 errmsg("invalid XPath expression")));
	else if (value == NULL)
		remove_node(node);
	else
	{
		if (work->new_doc == NULL)
		{
			/* The text takes the place of the node */
			work->node = xmlNewDocText(work->doc, content);
			if (work->node == NULL ||
				xmlAddPrevSibling(node, work->node) == NULL)
				ereport(ERROR,
						(errcode(ERRCODE_OUT_OF_MEMORY),
						 errmsg("could not insert node")));
			work->node = NULL;
		}
		else
			insert_new_nodes(work, node, XML_PLACE_BEFORE);
		remove_node(node);
	}
}
/* An argument, or NULL if it is null or the function doesn't have it */
static text *
get_text_arg(FunctionCallInfo fcinfo, int n)
{
	if (n >= PG_NARGS() || PG_ARGISNULL(n))
		return NULL;
	return PG_GETARG_TEXT_PP(n);
}
#endif							/* USE_LIBXML */

/*
 * xmltype IN function
 */
Datum
ivy_xmltype_in(PG_FUNCTION_ARGS)
{
#ifdef USE_LIBXML
	char	   *s = PG_GETARG_CSTRING(0);
	xmltype    *vardata;

	vardata = (xmltype *) cstring_to_text(s);

	PG_RETURN_XML_P(vardata);
#else
	NO_XML_SUPPORT();
	return 0;
#endif
}

/*
 * xmltype OUT function
 */
Datum
ivy_xmltype_out(PG_FUNCTION_ARGS)
{
	return xml_out(fcinfo);
}

/*
 * EXISTSNODE(data, xpath [, namespaces])
 */
Datum
ivy_existsnode(PG_FUNCTION_ARGS)
{
#ifdef USE_LIBXML
	text	   *data = get_text_arg(fcinfo, 0);
	text	   *xpath = get_text_arg(fcinfo, 1);
	text	   *namespaces = get_text_arg(fcinfo, 2);
	XmlWork    *work;
	int			count;

	if (data == NULL || xpath == NULL)
		PG_RETURN_NULL();

	work = xml_work_begin();
	PG_TRY();
	{
		xmlNodePtr *nodes;

		parse_document(work, data);
		count = select_nodes(work, xpath, namespaces, &nodes);
	}
	PG_CATCH();
	{
		xml_work_end(work, true);
		PG_RE_THROW();
	}
	PG_END_TRY();

	xml_work_end(work, false);
	PG_RETURN_INT32(count > 0 ? 1 : 0);
#else
	NO_XML_SUPPORT();
	return 0;
#endif
}

Datum
ivy_existsnode2(PG_FUNCTION_ARGS)
{
	return ivy_existsnode(fcinfo);
}

/*
 * EXTRACTVALUE(data, xpath [, namespaces])
 */
Datum
ivy_extractvalue(PG_FUNCTION_ARGS)
{
#ifdef USE_LIBXML
	text	   *data = get_text_arg(fcinfo, 0);
	text	   *xpath = get_text_arg(fcinfo, 1);
	text	   *namespaces = get_text_arg(fcinfo, 2);
	XmlWork    *work;
	text	   *result;

	if (data == NULL || xpath == NULL)
		PG_RETURN_NULL();

	work = xml_work_begin();
	PG_TRY();
	{
		xmlNodePtr *nodes;
		int			count;

		parse_document(work, data);
		count = select_nodes(work, xpath, namespaces, &nodes);
		if (count > 1)
			ereport(ERROR,
					(errcode(ERRCODE_DATA_EXCEPTION),
					 errmsg("EXTRACTVALUE returns value of only one node")));
		if (count == 1 && has_element_child(nodes[0]))
			ereport(ERROR,
					(errcode(ERRCODE_DATA_EXCEPTION),
					 errmsg("EXTRACTVALUE can only retrieve value of leaf node")));
		result = cstring_to_text(count == 1 ? node_content(work, nodes[0]) : "");
	}
	PG_CATCH();
	{
		xml_work_end(work, true);
		PG_RE_THROW();
	}
	PG_END_TRY();

	xml_work_end(work, false);
	PG_RETURN_TEXT_P(result);
#else
	NO_XML_SUPPORT();
	return 0;
#endif
}

Datum
ivy_extractvalue2(PG_FUNCTION_ARGS)
{
	return ivy_extractvalue(fcinfo);
}

/*
 * EXTRACT(data, xpath [, namespaces])
 */
Datum
ivy_extract(PG_FUNCTION_ARGS)
{
#ifdef USE_LIBXML
	text	   *data = get_text_arg(fcinfo, 0);
	text	   *xpath = get_text_arg(fcinfo, 1);
	text	   *namespaces = get_text_arg(fcinfo, 2);
	XmlWork    *work;
	xmltype    *result;

	if (data == NULL || xpath == NULL)
		PG_RETURN_NULL();

	work = xml_work_begin();
	PG_TRY();
	{
		xmlNodePtr *nodes;
		int			count;
		StringInfoData buf;

		initStringInfo(&buf);
		parse_document(work, data);
		count = select_nodes(work, xpath, namespaces, &nodes);
		for (int i = 0; i < count; i++)
		{
			CHECK_FOR_INTERRUPTS();
			append_node(work, &buf, nodes[i]);
			if (nodes[i]->type != XML_TEXT_NODE)
				appendStringInfoChar(&buf, '\n');
		}
		result = make_xmltype(&buf);
	}
	PG_CATCH();
	{
		xml_work_end(work, true);
		PG_RE_THROW();
	}
	PG_END_TRY();

	xml_work_end(work, false);
	if (VARSIZE_ANY_EXHDR(result) == 0)
		PG_RETURN_NULL();		/* no node matches */
	PG_RETURN_XML_P(result);
#else
	NO_XML_SUPPORT();
	return 0;
#endif
}

Datum
ivy_extract2(PG_FUNCTION_ARGS)
{
	return ivy_extract(fcinfo);
}

/*
 * DELETEXML(data, xpath [, namespaces])
 */
Datum
ivy_deletexml(PG_FUNCTION_ARGS)
{
#ifdef USE_LIBXML
	text	   *data = get_text_arg(fcinfo, 0);
	text	   *xpath = get_text_arg(fcinfo, 1);
	text	   *namespaces = get_text_arg(fcinfo, 2);
	XmlWork    *work;
	xmltype    *result;

	if (data == NULL || xpath == NULL)
		PG_RETURN_NULL();

	work = xml_work_begin();
	PG_TRY();
	{
		xmlNodePtr *nodes;
		int			count;

		parse_document(work, data);
		count = select_nodes_to_change(work, xpath, namespaces, &nodes);
		for (int i = count - 1; i >= 0; i--)
		{
			CHECK_FOR_INTERRUPTS();
			if (nodes[i]->type == XML_DOCUMENT_NODE)
				ereport(ERROR,
						(errcode(ERRCODE_DATA_EXCEPTION),
						 errmsg("Cannot remove document node with xpath ='/'")));
			remove_node(nodes[i]);
		}
		result = document_to_xmltype(work);
	}
	PG_CATCH();
	{
		xml_work_end(work, true);
		PG_RE_THROW();
	}
	PG_END_TRY();

	xml_work_end(work, false);
	PG_RETURN_XML_P(result);
#else
	NO_XML_SUPPORT();
	return 0;
#endif
}

Datum
ivy_deletexml2(PG_FUNCTION_ARGS)
{
	return ivy_deletexml(fcinfo);
}

/*
 * APPENDCHILDXML, INSERTXMLBEFORE and INSERTXMLAFTER:
 * (data, xpath, new_node [, namespaces])
 */
static Datum
insert_node(FunctionCallInfo fcinfo, XmlPlace place)
{
#ifdef USE_LIBXML
	text	   *data = get_text_arg(fcinfo, 0);
	text	   *xpath = get_text_arg(fcinfo, 1);
	text	   *new_node = get_text_arg(fcinfo, 2);

	if (data == NULL || xpath == NULL)
		PG_RETURN_NULL();
	if (new_node == NULL)
		PG_RETURN_DATUM(PG_GETARG_DATUM(0));
	PG_RETURN_XML_P(insert_xml(data, xpath, NULL, new_node,
							   get_text_arg(fcinfo, 3), place));
#else
	NO_XML_SUPPORT();
	return 0;
#endif
}

Datum
ivy_appendchildxml(PG_FUNCTION_ARGS)
{
	return insert_node(fcinfo, XML_PLACE_CHILD);
}

Datum
ivy_appendchildxml2(PG_FUNCTION_ARGS)
{
	return insert_node(fcinfo, XML_PLACE_CHILD);
}

Datum
ivy_insertxmlbefore(PG_FUNCTION_ARGS)
{
	return insert_node(fcinfo, XML_PLACE_BEFORE);
}

Datum
ivy_insertxmlbefore2(PG_FUNCTION_ARGS)
{
	return insert_node(fcinfo, XML_PLACE_BEFORE);
}

Datum
ivy_insertxmlafter(PG_FUNCTION_ARGS)
{
	return insert_node(fcinfo, XML_PLACE_AFTER);
}

Datum
ivy_insertxmlafter2(PG_FUNCTION_ARGS)
{
	return insert_node(fcinfo, XML_PLACE_AFTER);
}

/*
 * INSERTCHILDXML, INSERTCHILDXMLBEFORE and INSERTCHILDXMLAFTER:
 * (data, xpath, child, new_node [, namespaces])
 *
 * The child is the name of the new node for the first, and an XPath expression
 * relative to the other one for the others.
 */
static Datum
insert_child(FunctionCallInfo fcinfo, XmlPlace place)
{
#ifdef USE_LIBXML
	text	   *data = get_text_arg(fcinfo, 0);
	text	   *xpath = get_text_arg(fcinfo, 1);
	text	   *child = get_text_arg(fcinfo, 2);
	text	   *new_node = get_text_arg(fcinfo, 3);
	text	   *namespaces = get_text_arg(fcinfo, 4);

	if (data == NULL || xpath == NULL)
		PG_RETURN_NULL();
	if (child == NULL)
		ereport(ERROR,
				(errcode(ERRCODE_DATA_EXCEPTION),
				 errmsg("The document being inserted does not conform to specified child name")));
	if (VARSIZE_ANY_EXHDR(child) > 0 && *VARDATA_ANY(child) == '@')
		ereport(ERROR,
				(errcode(ERRCODE_FEATURE_NOT_SUPPORTED),
				 errmsg("attributes cannot be inserted")));

	if (place == XML_PLACE_CHILD)
	{
		if (new_node == NULL)
			ereport(ERROR,
					(errcode(ERRCODE_INTERNAL_ERROR),
					 errmsg("invalid XPath expression")));
		PG_RETURN_XML_P(insert_xml(data, xpath, child, new_node, namespaces, place));
	}

	if (new_node == NULL)
		PG_RETURN_DATUM(PG_GETARG_DATUM(0));
	xpath = cstring_to_text(psprintf("%s/%s", text_to_cstring(xpath),
									 text_to_cstring(child)));
	PG_RETURN_XML_P(insert_xml(data, xpath, NULL, new_node, namespaces, place));
#else
	NO_XML_SUPPORT();
	return 0;
#endif
}

Datum
ivy_insertchildxml(PG_FUNCTION_ARGS)
{
	return insert_child(fcinfo, XML_PLACE_CHILD);
}

Datum
ivy_insertchildxml2(PG_FUNCTION_ARGS)
{
	return insert_child(fcinfo, XML_PLACE_CHILD);
}

Datum
ivy_insertchildxmlbefore(PG_FUNCTION_ARGS)
{
	return insert_child(fcinfo, XML_PLACE_BEFORE);
}

Datum
ivy_insertchildxmlbefore2(PG_FUNCTION_ARGS)
{
	return insert_child(fcinfo, XML_PLACE_BEFORE);
}

Datum
ivy_insertchildxmlafter(PG_FUNCTION_ARGS)
{
	return insert_child(fcinfo, XML_PLACE_AFTER);
}

Datum
ivy_insertchildxmlafter2(PG_FUNCTION_ARGS)
{
	return insert_child(fcinfo, XML_PLACE_AFTER);
}

/*
 * UPDATEXML(data, xpath, value [, xpath, value ...] [, namespaces])
 *
 * The arguments are pointers to texts, or NULL for a null.  So is the result.
 */
xmltype *
updatexml(List *args)
{
#ifdef USE_LIBXML
	int			nargs = list_length(args);
	int			npairs = (nargs - 1) / 2;
	text	   *data = NULL;
	text	   *namespaces = NULL;
	XmlWork    *work;
	xmltype    *result;

	if (linitial(args) != NULL)
		data = DatumGetTextPP(PointerGetDatum(linitial(args)));
	if (data == NULL || VARSIZE_ANY_EXHDR(data) == 0)
		return (xmltype *) data;
	if (nargs % 2 == 0 && llast(args) != NULL)
		namespaces = DatumGetTextPP(PointerGetDatum(llast(args)));

	work = xml_work_begin();
	PG_TRY();
	{
		parse_document(work, data);

		for (int pair = 0; pair < npairs; pair++)
		{
			void	   *xpath_arg = list_nth(args, 1 + 2 * pair);
			void	   *value_arg = list_nth(args, 2 + 2 * pair);
			text	   *xpath = NULL;
			char	   *value = NULL;
			xmlNodePtr *nodes;
			int			count;

			if (xpath_arg != NULL)
				xpath = DatumGetTextPP(PointerGetDatum(xpath_arg));
			if (xpath == NULL || VARSIZE_ANY_EXHDR(xpath) == 0)
				ereport(ERROR,
						(errcode(ERRCODE_INTERNAL_ERROR),
						 errmsg("invalid XPath expression")));
			if (value_arg != NULL)
			{
				text	   *value_text = DatumGetTextPP(PointerGetDatum(value_arg));

				if (VARSIZE_ANY_EXHDR(value_text) > 0)
				{
					value = text_to_utf8(value_text);
					work->new_doc = parse_xml(value_text, false);
				}
			}

			count = select_nodes_to_change(work, xpath, namespaces, &nodes);
			for (int i = count - 1; i >= 0; i--)
			{
				CHECK_FOR_INTERRUPTS();
				update_node(work, nodes[i], value);
			}

			if (work->new_doc != NULL)
				xmlFreeDoc(work->new_doc);
			work->new_doc = NULL;
		}
		result = document_to_xmltype(work);
	}
	PG_CATCH();
	{
		xml_work_end(work, true);
		PG_RE_THROW();
	}
	PG_END_TRY();

	xml_work_end(work, false);
	return result;
#else
	NO_XML_SUPPORT();
	return NULL;
#endif
}

#ifdef USE_LIBXML
/*
 * Parse a value and get the name of its root element, which is NULL for a
 * fragment.  Returns false if it isn't XML.
 */
static bool
get_root_name(const text *data, bool fragment_ok, char **rootname)
{
	XmlWork    *work = xml_work_begin();
	bool		result;

	*rootname = NULL;
	PG_TRY();
	{
		work->doc = parse_xml(data, false);
		if (work->doc != NULL)
		{
			char	   *name = pstrdup((const char *) xmlDocGetRootElement(work->doc)->name);

			*rootname = pg_any_to_server(name, strlen(name), PG_UTF8);
		}
		else if (fragment_ok)
			work->doc = parse_xml(data, true);
		result = (work->doc != NULL);
	}
	PG_CATCH();
	{
		xml_work_end(work, true);
		PG_RE_THROW();
	}
	PG_END_TRY();

	xml_work_end(work, false);
	return result;
}
#endif

/*
 * XMLISVALID(data): is it a document?
 */
Datum
ivy_xmlisvalid(PG_FUNCTION_ARGS)
{
#ifdef USE_LIBXML
	text	   *data = get_text_arg(fcinfo, 0);
	char	   *rootname;

	if (data == NULL || VARSIZE_ANY_EXHDR(data) == 0)
		PG_RETURN_INT32(1);
	PG_RETURN_INT32(get_root_name(data, false, &rootname) ? 1 : 0);
#else
	NO_XML_SUPPORT();
	return 0;
#endif
}

/*
 * The methods of XMLTYPE.  EXISTSNODE and EXTRACT are the functions above.
 */

/* XMLTYPE(string) and XMLTYPE.CREATEXML(string) */
Datum
ivy_xmltype_createxml(PG_FUNCTION_ARGS)
{
#ifdef USE_LIBXML
	text	   *data = PG_GETARG_TEXT_P(0);
	char	   *rootname;

	if (!get_root_name(data, false, &rootname))
		ereport(ERROR,
				(ora_errcode(31011),
				 errmsg("ORA-31011: XML parsing failed")));
	PG_RETURN_XML_P((xmltype *) data);
#else
	NO_XML_SUPPORT();
	return 0;
#endif
}

/* GETSTRINGVAL and GETCLOBVAL */
Datum
ivy_xmltype_getstringval(PG_FUNCTION_ARGS)
{
	PG_RETURN_TEXT_P(cstring_to_text(DatumGetCString(DirectFunctionCall1(xml_out,
																		 PG_GETARG_DATUM(0)))));
}

/* GETNUMBERVAL: XML has a decimal point, whatever the session uses */
Datum
ivy_xmltype_getnumberval(PG_FUNCTION_ARGS)
{
	static const char *const blanks = " \t\n\r";
	char	   *str = text_to_cstring(PG_GETARG_TEXT_PP(0));
	size_t		ndigits;

	if (strchr(str, '<') != NULL)
		ereport(ERROR,
				(ora_errcode(19084),
				 errmsg("ORA-19084: invalid number for function getNumberVal")));
	str += strspn(str, blanks);
	ndigits = strspn(str, "0123456789+-.eE");
	if (ndigits == 0 || str[ndigits + strspn(str + ndigits, blanks)] != '\0')
		ereport(ERROR,
				(ora_errcode(1722),
				 errmsg("ORA-01722: invalid number")));
	return DirectFunctionCall3(numeric_in, CStringGetDatum(str),
							   ObjectIdGetDatum(InvalidOid), Int32GetDatum(-1));
}

Datum
ivy_xmltype_isfragment(PG_FUNCTION_ARGS)
{
#ifdef USE_LIBXML
	char	   *rootname;

	if (!get_root_name(PG_GETARG_TEXT_PP(0), true, &rootname))
		ereport(ERROR,
				(ora_errcode(31011),
				 errmsg("ORA-31011: XML parsing failed")));
	PG_RETURN_INT32(rootname == NULL ? 1 : 0);
#else
	NO_XML_SUPPORT();
	return 0;
#endif
}

Datum
ivy_xmltype_getrootelement(PG_FUNCTION_ARGS)
{
#ifdef USE_LIBXML
	char	   *rootname;

	if (!get_root_name(PG_GETARG_TEXT_PP(0), true, &rootname))
		ereport(ERROR,
				(ora_errcode(31011),
				 errmsg("ORA-31011: XML parsing failed")));
	if (rootname == NULL)
		PG_RETURN_NULL();
	PG_RETURN_TEXT_P(cstring_to_text(rootname));
#else
	NO_XML_SUPPORT();
	return 0;
#endif
}
