class RecordingPublisher:
    def __init__(self):
        self.messages = []
        self.connected = True

    def publish(self, topic, payload="", retain=False):
        if not self.connected:
            return False
        self.messages.append((topic, payload, retain))
        return True

    def last(self):
        out = {}
        for topic, payload, retain in self.messages:
            out[topic] = (payload, retain)
        return out

    def clear(self):
        self.messages.clear()


def publisher_map(source):
    if isinstance(source, RecordingPublisher):
        return source.last()
    out = {}
    for topic, payload, retain in source:
        out[topic] = (payload, retain)
    return out
