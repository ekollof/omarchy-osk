import QtQuick
import "../Predict.fr.js" as Dict

QtObject {
    function suggest(prefix, limit) { return Dict.suggest(prefix, limit) }
    function wordCount() { return Dict.wordCount() }
    function has(word) { return Dict.has(word) }
}
