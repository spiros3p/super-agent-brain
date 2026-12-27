import unittest

from cli import count_lines, count_words


class TestCountLines(unittest.TestCase):
    def test_two_lines_trailing_newline(self):
        self.assertEqual(count_lines("one\ntwo\n"), 2)

    def test_two_lines_no_trailing_newline(self):
        self.assertEqual(count_lines("one\ntwo"), 2)

    def test_single_line(self):
        self.assertEqual(count_lines("one"), 1)

    def test_empty(self):
        self.assertEqual(count_lines(""), 0)


class TestCountWords(unittest.TestCase):
    def test_words(self):
        self.assertEqual(count_words("one two three"), 3)


if __name__ == "__main__":
    unittest.main()
