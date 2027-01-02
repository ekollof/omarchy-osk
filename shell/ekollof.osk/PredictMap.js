// Which dictionary the suggestion strip loads for an xkb layout spec.
//
// The base code is not enough: `ca` is French (Canada) unless the variant
// is `eng`, and `ch(fr*)` is French while `ch` is German. Variants that
// type a language we don't ship (Russian, Turkish, Saami, …) get no strip
// rather than the wrong word list. Returns a Loader source relative to
// Osk.qml, or "" when suggestions should stay hidden.
//
// Dictionaries themselves are not imported here. Osk.qml loads one host
// through a Loader only while suggestions are on, so a keepLoaded overlay
// does not parse every word list at shell start.

var FILES = {
    us: "predict/en.qml",
    gb: "predict/en.qml",
    ie: "predict/en.qml",
    au: "predict/en.qml",
    dk: "predict/da.qml",
    de: "predict/de.qml",
    at: "predict/de.qml",
    ch: "predict/de.qml",
    es: "predict/es.qml",
    fr: "predict/fr.qml",
    be: "predict/fr.qml",
    it: "predict/it.qml",
    nl: "predict/nl.qml",
    pt: "predict/pt.qml",
    br: "predict/pt.qml",
    sv: "predict/sv.qml",
    se: "predict/sv.qml",
    no: "predict/nb.qml",
    nb: "predict/nb.qml",
    fi: "predict/fi.qml",
    pl: "predict/pl.qml"
}

function fileFor(layout) {
    var spec = String(layout || "").trim().toLowerCase()
    var paren = spec.indexOf("(")
    var base = (paren < 0 ? spec : spec.slice(0, paren)).split(",")[0]
    var variant = ""
    if (paren >= 0 && spec.charAt(spec.length - 1) === ")")
        variant = spec.slice(paren + 1, -1)
    if (!/^[a-z0-9_-]+$/.test(base))
        return ""
    if (variant && !/^[a-z0-9_-]+$/.test(variant))
        return ""

    if (base === "ca") {
        if (variant === "eng")
            return "predict/en.qml"
        if (variant === "" || variant === "fr" || variant === "fr-dvorak" ||
            variant === "fr-legacy" || variant === "multix" || variant === "olpc")
            return "predict/fr.qml"
        return ""
    }
    if (base === "ch") {
        if (variant.indexOf("fr") === 0 || variant === "sun_type6_fr")
            return "predict/fr.qml"
        if (variant === "" || variant === "basic" || variant === "legacy" ||
            variant === "de" || variant === "de_nodeadkeys" || variant === "de_mac" ||
            variant === "sun_type6_de")
            return "predict/de.qml"
        return ""
    }
    if (base === "de" && variant === "pl")
        return "predict/pl.qml"
    if (base === "de" && (variant === "tr" || variant === "ro" || variant === "ro_nodeadkeys" ||
                          variant.indexOf("ru") === 0))
        return ""
    if (base === "gb" && variant === "pl")
        return "predict/pl.qml"
    if (base === "gb" && variant === "gla")
        return ""
    if ((base === "se" || base === "no" || base === "fi") &&
        (variant === "rus" || variant === "smi" || variant === "smi_nodeadkeys"))
        return ""
    if (base === "br" && variant === "rus")
        return ""
    if (base === "fr" && (variant === "geo" || variant === "bre" || variant === "oci"))
        return ""
    if (base === "it" && variant === "geo")
        return ""
    if (base === "ie" && (variant === "ogam" || variant === "ogam_is434"))
        return ""
    return FILES[base] || ""
}
