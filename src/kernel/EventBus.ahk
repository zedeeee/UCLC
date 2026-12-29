#Requires AutoHotkey v2.0

; UCLC Microkernel in-process EventBus.
; Zero GUI / zero MsgBox; supports exact topics, "*" wildcard subscribers,
; re-entrant safe Unsubscribe/Clear during Publish, and per-listener error isolation.

class UclcEventBus {
    _next_token := 0
    _topics := ""
    _by_token := ""

    __New() {
        this._next_token := 0
        this._topics := Map()
        this._by_token := Map()
    }

    Subscribe(topic, callback) {
        if !(topic is String) || Trim(topic) == ""
            throw ValueError("EventBus topic must be a non-empty String", -1)
        if !IsObject(callback) || !HasMethod(callback, "Call")
            throw ValueError("EventBus callback must be callable", -1)

        this._next_token += 1
        token := this._next_token
        entry := {
            token: token,
            topic: topic,
            callback: callback,
            is_wildcard: (topic == "*"),
            active: true
        }

        if !this._topics.Has(topic)
            this._topics[topic] := []
        this._topics[topic].Push(entry)
        this._by_token[token] := entry
        return token
    }

    Unsubscribe(token) {
        if !(token is Integer) || !this._by_token.Has(token)
            return false

        entry := this._by_token.Delete(token)
        entry.active := false

        topic := entry.topic
        if this._topics.Has(topic) {
            list := this._topics[topic]
            for idx, item in list {
                if (item.token == token) {
                    list.RemoveAt(idx)
                    break
                }
            }
            if (list.Length == 0)
                this._topics.Delete(topic)
        }
        return true
    }

    Publish(topic, payload := "") {
        if !(topic is String) || Trim(topic) == ""
            throw ValueError("EventBus topic must be a non-empty String", -1)
        if (topic == "*")
            throw ValueError("EventBus cannot publish directly to wildcard topic '*'", -1)

        snapshot := []
        if this._topics.Has(topic) {
            for entry in this._topics[topic]
                snapshot.Push(entry)
        }
        if this._topics.Has("*") {
            for entry in this._topics["*"]
                snapshot.Push(entry)
        }

        delivered := 0
        errors := []

        for entry in snapshot {
            if (!entry.active)
                continue
            cb := entry.callback
            try {
                if (entry.is_wildcard)
                    cb.Call(topic, payload)
                else
                    cb.Call(payload)
                delivered += 1
            } catch Error as e {
                errors.Push({
                    token: entry.token,
                    topic: topic,
                    message: e.Message
                })
            } catch Any as raw_err {
                errors.Push({
                    token: entry.token,
                    topic: topic,
                    message: IsObject(raw_err) ? Type(raw_err) : String(raw_err)
                })
            }
        }

        return { delivered: delivered, errors: errors }
    }

    ListenerCount(topic := "") {
        if !(topic is String)
            throw ValueError("EventBus topic must be a String", -1)
        if (topic == "")
            return this._by_token.Count
        return this._topics.Has(topic) ? this._topics[topic].Length : 0
    }

    Clear() {
        for _, entry in this._by_token
            entry.active := false
        this._by_token := Map()
        this._topics := Map()
    }
}
