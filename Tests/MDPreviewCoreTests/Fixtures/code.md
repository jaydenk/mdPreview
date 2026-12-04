# Code samples

Inline `code`, ``double `backtick` code`` and a trailing \
hard break.

```swift
struct Point {
    var x: Double
    var y: Double
}
```

~~~python
def greet(name):
    return f"Hello, {name}"
~~~

````markdown
```
nested fence inside a longer fence
```
````

```c\+
int main(void) { return 0; }
```

```js title="example.js" &amp; more
console.log("info string with spaces");
```

    indented code block
    second line

```


blank lines before code
```

- A list item with code:

  ```sh
  echo "inside a list item"
  ```

- [ ] A task followed by code

  ```text
  - [ ] not a task inside code
  ```

> ```diff
> - removed
> + added
> ```

```
an unterminated fence runs to the end of the file
