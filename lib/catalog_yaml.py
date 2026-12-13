"""Read Itotadori YAML as literal strings using the optional PyYAML backend."""
import json
import os
import sys

import yaml


class CatalogLoader(yaml.BaseLoader):
    def compose_node(self, parent, index):
        event = self.peek_event()
        if getattr(event, "anchor", None) or getattr(event, "tag", None):
            raise ValueError(os.environ["ITO_TAGS_ANCHORS_AND_ALIASES_ARE_NOT_SUPPORTED"])
        return super().compose_node(parent, index)

    def compose_scalar_node(self, anchor):
        node = super().compose_scalar_node(anchor)
        # Keep plain null distinct from the quoted string for stage definitions and overrides.
        if node.style is None and node.value in ("null", "Null", "NULL", "~", ""):
            node.tag = "itotadori:plain-null"
        return node

    def construct_mapping(self, node, deep=False):
        result = super().construct_mapping(node, deep=deep)
        if len(result) != len(node.value) or "" in result or "<<" in result:
            raise ValueError(os.environ["ITO_INVALID_OR_DUPLICATE_YAML_KEY"])
        return result


class PlainNull(str):
    pass


CatalogLoader.add_constructor("itotadori:plain-null", lambda loader, node: PlainNull(node.value))


def normalize_stage_nulls(settings):
    if not isinstance(settings, dict) or not isinstance(settings.get("stages"), dict):
        return
    stages = settings["stages"]
    for name, stage in stages.items():
        if isinstance(stage, PlainNull):
            stages[name] = None
        elif isinstance(stage, dict):
            for field in ("source_branch", "job"):
                if isinstance(stage.get(field), PlainNull):
                    stage[field] = None


def catalog_document(document):
    normalize_stage_nulls(document)
    if isinstance(document, dict):
        for section in ("profiles", "projects"):
            entries = document.get(section)
            if isinstance(entries, dict):
                for settings in entries.values():
                    normalize_stage_nulls(settings)
    return document


try:
    with open(sys.argv[1], encoding="utf-8-sig") as source:
        print(json.dumps(catalog_document(yaml.load(source, Loader=CatalogLoader)), ensure_ascii=False))
except (OSError, UnicodeError, yaml.YAMLError):
    sys.exit(os.environ["ITO_YAML_READ_FAILED"])
except ValueError as error:
    sys.exit(os.environ["ITO_ITOTADORI_YAML_CATALOG"] + str(error))
