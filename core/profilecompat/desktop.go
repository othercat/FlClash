// Package profilecompat expands optional desktop settings in shared profiles.
package profilecompat

import (
	"errors"
	"fmt"
	"net/netip"
	"strings"

	"gopkg.in/yaml.v3"
)

// DesktopKey is ignored by clients that only understand standard Clash keys.
const DesktopKey = "x-flclash-desktop"

// ExpandDesktop restores desktop-only nodes, groups and DNS policies before the
// normal core parser runs. Profiles without the extension are returned verbatim.
// Errors describe the schema, never profile values such as node credentials.
func ExpandDesktop(input []byte) ([]byte, error) {
	var root map[string]any
	if err := yaml.Unmarshal(input, &root); err != nil {
		return nil, errors.New("invalid profile YAML")
	}
	raw, exists := root[DesktopKey]
	if !exists {
		return input, nil
	}
	ext, ok := raw.(map[string]any)
	if !ok {
		return nil, schemaError("extension must be a mapping")
	}
	for key := range ext {
		switch key {
		case "proxies", "proxy-order", "proxy-groups", "proxy-providers",
			"rules-before", "dns", "tun", "secret":
		default:
			return nil, schemaError("unsupported extension field")
		}
	}

	_, hasOrder := ext["proxy-order"]
	if _, add := ext["proxies"]; add || hasOrder {
		common, err := namedList(root["proxies"], "proxies", true)
		if err != nil {
			return nil, err
		}
		extra, err := namedList(ext["proxies"], "extension proxies", true)
		if err != nil {
			return nil, err
		}
		combined := append(common, extra...)
		byName := make(map[string]any, len(combined))
		for _, item := range combined {
			name := item.(map[string]any)["name"].(string)
			if _, duplicate := byName[name]; duplicate {
				return nil, schemaError("proxy names must be unique across common and extension lists")
			}
			byName[name] = item
		}
		if order, present := ext["proxy-order"]; present {
			names, ok := order.([]any)
			if !ok || len(names) != len(combined) {
				return nil, schemaError("proxy-order must list every merged proxy exactly once")
			}
			combined = make([]any, 0, len(names))
			for _, value := range names {
				name, ok := value.(string)
				item, exists := byName[name]
				if !ok || !exists {
					return nil, schemaError("proxy-order must list every merged proxy exactly once")
				}
				combined = append(combined, item)
				delete(byName, name)
			}
		}
		root["proxies"] = combined
	}
	if groups, present := ext["proxy-groups"]; present {
		list, err := namedList(groups, "extension proxy-groups", false)
		if err != nil {
			return nil, err
		}
		// Replace the common list, so clients can use different group membership
		// without changing a group's position or default selection on desktop.
		root["proxy-groups"] = list
	}
	if providers, present := ext["proxy-providers"]; present {
		extra, ok := providers.(map[string]any)
		if !ok {
			return nil, schemaError("proxy-providers must be a mapping")
		}
		base, err := optionalMap(root, "proxy-providers")
		if err != nil {
			return nil, err
		}
		for name, provider := range extra {
			_, duplicate := base[name]
			if _, ok := provider.(map[string]any); !ok || name == "" || duplicate {
				return nil, schemaError("providers require unique names and mappings")
			}
			base[name] = provider
		}
	}
	if before, present := ext["rules-before"]; present {
		rules, err := insertRules(root["rules"], before)
		if err != nil {
			return nil, err
		}
		root["rules"] = rules
	}
	if value, present := ext["secret"]; present {
		secret, ok := value.(string)
		if !ok || secret == "" || root["secret"] != nil {
			return nil, schemaError("expected one nonempty desktop secret")
		}
		root["secret"] = secret
	}
	if tun, present := ext["tun"]; present {
		overlay, ok := tun.(map[string]any)
		if !ok {
			return nil, schemaError("extension tun must be a mapping")
		}
		base, err := optionalMap(root, "tun")
		if err != nil {
			return nil, err
		}
		for key, value := range overlay {
			switch key {
			case "stack":
				if value != "gvisor" && value != "system" && value != "mixed" {
					return nil, schemaError("invalid desktop stack")
				}
			case "route-exclude-address":
				addresses, ok := value.([]any)
				if !ok {
					return nil, schemaError("expected a list of excluded prefixes")
				}
				for _, address := range addresses {
					s, _ := address.(string)
					if _, err := netip.ParsePrefix(s); err != nil {
						return nil, schemaError("invalid excluded prefix")
					}
				}
			default:
				return nil, schemaError("unsupported desktop tun field")
			}
			base[key] = value
		}
	}
	if dns, present := ext["dns"]; present {
		overlay, ok := dns.(map[string]any)
		if !ok {
			return nil, schemaError("extension dns must be a mapping")
		}
		for key := range overlay {
			if key != "nameserver-policy" && key != "listen" {
				return nil, schemaError("unsupported desktop dns field")
			}
		}
		if value, present := overlay["listen"]; present {
			s, _ := value.(string)
			addr, err := netip.ParseAddrPort(s)
			if err != nil || !addr.Addr().IsLoopback() || addr.Port() == 0 {
				return nil, schemaError("desktop DNS must listen on loopback")
			}
			base, err := optionalMap(root, "dns")
			if err != nil {
				return nil, err
			}
			base["listen"] = s
		}
		if policy, present := overlay["nameserver-policy"]; present {
			entries, ok := policy.(map[string]any)
			if !ok {
				return nil, schemaError("extension nameserver-policy must be a mapping")
			}
			for _, value := range entries {
				if !validResolvers(value) {
					return nil, schemaError("extension DNS policies require a resolver string or nonempty string list")
				}
			}
			baseDNS, err := optionalMap(root, "dns")
			if err != nil {
				return nil, err
			}
			basePolicy, err := optionalMap(baseDNS, "nameserver-policy")
			if err != nil {
				return nil, err
			}
			for name, value := range entries {
				basePolicy[name] = value
			}
		}
	}
	delete(root, DesktopKey)
	output, err := yaml.Marshal(root)
	if err != nil {
		return nil, schemaError("cannot encode expanded profile")
	}
	return output, nil
}

// Anchor each block on an exact common rule. Numeric offsets would silently
// move desktop exceptions when someone edits the shared list.
func insertRules(raw, before any) ([]any, error) {
	rules, ok := raw.([]any)
	blocks, valid := before.(map[string]any)
	if !ok || !valid {
		return nil, schemaError("rules-before requires a rule list and a mapping")
	}
	seen := make(map[string]bool, len(blocks))
	out := make([]any, 0, len(rules))
	for _, rawRule := range rules {
		rule, ok := rawRule.(string)
		if !ok || rule == "" {
			return nil, schemaError("expected nonempty common rules")
		}
		if rawBlock, found := blocks[rule]; found {
			block, ok := rawBlock.([]any)
			if !ok || len(block) == 0 || seen[rule] {
				return nil, schemaError("expected one nonempty block per unique anchor")
			}
			seen[rule] = true
			for _, item := range block {
				line, _ := item.(string)
				kind, _, hasComma := strings.Cut(line, ",")
				switch strings.TrimSpace(kind) {
				case "PROCESS-NAME", "PROCESS-PATH", "AND":
					if !hasComma {
						return nil, schemaError("invalid desktop rule")
					}
				default:
					return nil, schemaError("unsupported desktop rule type")
				}
				out = append(out, line)
			}
		}
		out = append(out, rule)
	}
	if len(seen) != len(blocks) {
		return nil, schemaError("missing desktop rule anchor")
	}
	return out, nil
}

func namedList(value any, field string, optional bool) ([]any, error) {
	if value == nil && optional {
		return nil, nil
	}
	list, ok := value.([]any)
	if !ok {
		return nil, schemaError(field + " must be a list of named mappings")
	}
	seen := make(map[string]bool, len(list))
	for _, value := range list {
		item, ok := value.(map[string]any)
		if !ok {
			return nil, schemaError(field + " must be a list of named mappings")
		}
		name, ok := item["name"].(string)
		if !ok || name == "" || seen[name] {
			return nil, schemaError(field + " must have unique nonempty string names")
		}
		seen[name] = true
	}
	return list, nil
}

func optionalMap(parent map[string]any, key string) (map[string]any, error) {
	if value, exists := parent[key]; exists && value != nil {
		mapping, ok := value.(map[string]any)
		if !ok {
			return nil, schemaError(key + " must be a mapping")
		}
		return mapping, nil
	}
	mapping := make(map[string]any)
	parent[key] = mapping
	return mapping, nil
}

func validResolvers(value any) bool {
	if resolver, ok := value.(string); ok {
		return resolver != ""
	}
	list, ok := value.([]any)
	if !ok || len(list) == 0 {
		return false
	}
	for _, entry := range list {
		if resolver, ok := entry.(string); !ok || resolver == "" {
			return false
		}
	}
	return true
}

func schemaError(message string) error {
	return fmt.Errorf("%s: %s", DesktopKey, message)
}
