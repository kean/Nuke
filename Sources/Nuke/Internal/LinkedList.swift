// The MIT License (MIT)
//
// Copyright (c) 2015-2026 Alexander Grebenyuk (github.com/kean).

import Foundation

/// A doubly linked list.
final class LinkedList<Element> {
    // first <-> node <-> ... <-> last
    private(set) var first: Node?
    private(set) var last: Node?

    deinit {
        // This way we make sure that the deallocations do not happen recursively
        // (and potentially overflow the stack).
        removeAllElements()
    }

    var isEmpty: Bool {
        last == nil
    }

    /// The number of elements in the list.
    ///
    /// - note: O(n). Testing and debug purposes.
    /// The elements, in order. O(n).
    var elements: [Element] {
        var elements: [Element] = []
        var node = first
        while let current = node {
            elements.append(current.value)
            node = current.next
        }
        return elements
    }

    var count: Int {
        var count = 0
        var node = first
        while let current = node {
            count += 1
            node = current.next
        }
        return count
    }

    /// Adds an element to the end of the list.
    @discardableResult
    func append(_ element: Element) -> Node {
        let node = Node(value: element)
        append(node)
        return node
    }

    /// Adds a node to the beginning of the list.
    func prepend(_ node: Node) {
        if let first {
            first.previous = node
            node.next = first
            self.first = node
        } else {
            first = node
            last = node
        }
    }

    /// Adds a node to the end of the list.
    func append(_ node: Node) {
        if let last {
            last.next = node
            node.previous = last
            self.last = node
        } else {
            last = node
            first = node
        }
    }

    /// Moves an existing node to the end of the list. The node must already
    /// be in this list. Faster than `remove` + `append` because it skips
    /// the no-op when the node is already last and avoids redundant writes.
    func moveToLast(_ node: Node) {
        guard node !== last else { return }
        let next = node.next // non-nil since node !== last
        if let previous = node.previous {
            previous.next = next
        } else {
            first = next
        }
        next?.previous = node.previous
        node.previous = last
        node.next = nil
        last?.next = node
        last = node
    }

    func remove(_ node: Node) {
        node.next?.previous = node.previous // node.previous is nil if node=first
        node.previous?.next = node.next // node.next is nil if node=last
        if node === last {
            last = node.previous
        }
        if node === first {
            first = node.next
        }
        node.next = nil
        node.previous = nil
    }

    func removeAllElements() {
        removeAllNodes()?.unlinkFollowing()
    }

    /// Removes all nodes without releasing them, and returns the first one,
    /// which keeps the others: call `unlinkFollowing()` on it to release them,
    /// such as after unlocking a lock.
    func removeAllNodes() -> Node? {
        let node = first
        last = nil
        first = nil
        return node
    }

    final class Node {
        var value: Element
        fileprivate var next: Node?
        fileprivate var previous: Node?

        init(value: Element) {
            self.value = value
        }

        /// Links a node removed from its list to `next`, to chain the removed
        /// nodes for `unlinkFollowing()` to release later.
        func link(to next: Node?) {
            self.next = next
        }

        /// Unlinks the nodes that follow this one, so that they are released
        /// one at a time rather than recursively, which could overflow the
        /// stack.
        func unlinkFollowing() {
            var node = self
            while let next = node.next {
                node.next = nil
                next.previous = nil
                node = next
            }
        }
    }
}
